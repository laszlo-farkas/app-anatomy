import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// What the Overview may and may not say.
///
/// Fixtures only — nothing here depends on Safari or Visual Studio Code being installed. The
/// real applications are validated separately, by driving the built app.
final class ApplicationOverviewTests: XCTestCase {
    private func application(name: String = "Fixture",
                             size: Int64? = 1_048_576) -> InstalledApplication {
        let url = URL(fileURLWithPath: "/Applications/Fixture.app")
        return InstalledApplication(
            id: url, url: url, name: name, bundleIdentifier: "com.example.Fixture",
            version: "1.0", build: "100", minimumSystemVersion: "14.0", executableName: "Fixture",
            packageType: "APPL", category: nil, isSystemApp: false, sizeInBytes: size,
            canonicalPath: url.path)
    }

    private func builder() -> ApplicationOverviewBuilder {
        ApplicationOverviewBuilder(application: application())
    }

    // MARK: Structure

    func testTheOverviewAlwaysOffersTheFiveQuestionsInOrder() {
        let overview = builder().build()
        XCTAssertEqual(overview.bands.map(\.kind),
                       [.identity, .trust, .reach, .makeUp, .rightNow])
    }

    func testEachBandNamesTheQuestionItAnswers() {
        for kind in OverviewBand.Kind.allCases {
            XCTAssertFalse(kind.question.isEmpty, "\(kind) answers no stated question.")
            XCTAssertTrue(kind.question.hasSuffix("?"), "\(kind)'s question is not a question.")
        }
    }

    /// The five questions are the promise. A band that disappears answers one of them with
    /// silence, which reads as "nothing to report" rather than "not established".
    func testNoBandCanDisappearHoweverLittleIsKnown() {
        let overview = ApplicationOverviewBuilder(
            application: InstalledApplication(
                id: URL(fileURLWithPath: "/Applications/Bare.app"),
                url: URL(fileURLWithPath: "/Applications/Bare.app"), name: "Bare",
                bundleIdentifier: nil, version: nil, build: nil, minimumSystemVersion: nil,
                executableName: nil, packageType: nil, category: nil, isSystemApp: false,
                sizeInBytes: nil, canonicalPath: "/Applications/Bare.app")).build()
        XCTAssertEqual(overview.populatedBands.count, 5)
        for band in overview.bands {
            XCTAssertNotNil(band.absence, "\(band.kind) is empty and says nothing about why.")
        }
    }

    func testTheOverviewIsTheSameForTheSameInputs() {
        let first = builder().build().statements.map(\.id)
        let second = builder().build().statements.map(\.id)
        XCTAssertEqual(first, second, "Two builds of one reading must not differ.")
    }

    /// A band whose inputs have not arrived is absent, never a row of blanks.
    func testBandsWithoutInputsAreAbsentWithAReason() throws {
        let overview = builder().build()
        let trust = try XCTUnwrap(overview.band(.trust))
        XCTAssertNotNil(trust.absence)
        XCTAssertTrue(trust.statements.isEmpty)
        let makeUp = try XCTUnwrap(overview.band(.makeUp))
        XCTAssertEqual(makeUp.absence?.reason, .unknown,
                       "An unread bundle is an absence, not zero components.")
        let reach = try XCTUnwrap(overview.band(.reach))
        XCTAssertNotNil(reach.absence,
                        "A hidden Reach band would read as “it cannot reach anything”.")
    }

    // MARK: Runtime — the strictest wording

    func testBeforeAnySampleTheRuntimeBandIsNotMonitoredRatherThanEmpty() throws {
        let band = try XCTUnwrap(builder().build().band(.rightNow))
        XCTAssertEqual(band.absence?.reason, .notMonitored)
        XCTAssertTrue(band.statements.isEmpty)
    }

    /// The distinction the band exists for: not running is not a measurement of zero.
    func testANotRunningApplicationIsAbsentAndNeverZero() throws {
        var subject = builder()
        subject.hasSampledRuntime = true
        subject.processes = ProcessSnapshot(processes: [], capturedAt: Date())
        let band = try XCTUnwrap(subject.build().band(.rightNow))

        XCTAssertEqual(band.absence?.reason, .notApplicable)
        XCTAssertTrue(band.statements.isEmpty, "No statement may carry a zero here.")
        let explanation = try XCTUnwrap(band.absence?.explanation)
        XCTAssertTrue(explanation.contains("not running"))
        XCTAssertTrue(explanation.contains("Nothing here was measured as zero."))
        for forbidden in ["Processes: 0", "Files: 0", "Sockets: 0"] {
            XCTAssertFalse(explanation.contains(forbidden))
        }
    }

    private func runtime(processes: Int, objects: Int, inspected: Int? = nil,
                         sockets: Int = 0) -> ApplicationOverviewBuilder {
        var subject = builder()
        subject.hasSampledRuntime = true
        let running = (0..<processes).map { index in
            RunningProcess(identity: ProcessIdentity(pid: pid_t(10 + index),
                                                     startedAt: Date(timeIntervalSince1970: 1)),
                           parentID: 1, name: "Fixture \(index)",
                           executableURL: URL(fileURLWithPath: "/Applications/Fixture.app/x"))
        }
        subject.processes = ProcessSnapshot(processes: running, capturedAt: Date())
        let reached = inspected ?? processes
        var readings: [ProcessFileReading] = []
        for (index, process) in running.enumerated() {
            if index < reached {
                let descriptors = index == 0 ? (0..<objects).map { n in
                    OpenFileDescriptor(
                        process: process.identity, descriptor: Int32(3 + n),
                        path: "/private/tmp/f\(n)", isPathComplete: true, kind: .regularFile,
                        object: FileObjectIdentity(deviceID: 1, inode: UInt64(n)), linkCount: 1,
                        sizeBytes: 10, access: OpenFileInspector.accessMode(0x1), observedAt: Date())
                } : []
                readings.append(ProcessFileReading(
                    process: process.identity, processName: process.name, component: nil,
                    descriptors: .known(descriptors, .observed("test", by: .openFiles)),
                    socketDescriptorCount: index == 0 ? sockets : 0, observedAt: Date()))
            } else {
                readings.append(ProcessFileReading(
                    process: process.identity, processName: process.name, component: nil,
                    descriptors: .absent(.accessRestricted(because: "Refused.")), observedAt: Date()))
            }
        }
        subject.openFiles = OpenFileSnapshot(
            applicationURL: URL(fileURLWithPath: "/Applications/Fixture.app"),
            readings: readings, startedAt: Date(), completedAt: Date())
        return subject
    }

    func testRuntimeStatementsDescribeObservationRatherThanBehaviour() throws {
        let band = try XCTUnwrap(runtime(processes: 3, objects: 5, sockets: 7).build().band(.rightNow))
        let texts = band.statements.map(\.text)
        XCTAssertTrue(texts.contains("Processes discovered"))
        XCTAssertTrue(texts.contains("Filesystem objects observed open"))
        XCTAssertTrue(texts.contains("Network socket descriptors held"))
        for statement in band.statements {
            let words = statement.text.lowercased()
            for claim in ["uses", "accessed", " read ", " wrote ", "modified", "owns"] {
                XCTAssertFalse(words.contains(claim), "“\(statement.text)” claims behaviour.")
            }
        }
    }

    func testEveryRuntimeStatementCarriesItsLimitation() throws {
        let band = try XCTUnwrap(runtime(processes: 2, objects: 4, sockets: 3).build().band(.rightNow))
        let objects = try XCTUnwrap(band.statements.first { $0.text.contains("observed open") })
        XCTAssertTrue(try XCTUnwrap(objects.limitation).contains("not one instant"))
        XCTAssertTrue(try XCTUnwrap(objects.limitation).contains("not a record of what the application has used"))
        let sockets = try XCTUnwrap(band.statements.first { $0.text.contains("socket") })
        XCTAssertTrue(try XCTUnwrap(sockets.limitation).contains("A socket is not traffic."))
    }

    // MARK: Coverage is not confidence

    func testPartialCoverageKeepsEveryObservationAndItsConfidence() throws {
        let band = try XCTUnwrap(runtime(processes: 5, objects: 152, inspected: 4).build().band(.rightNow))

        let objects = try XCTUnwrap(band.statements.first { $0.text.contains("observed open") })
        XCTAssertEqual(objects.value, "152", "A refusal elsewhere does not reduce what was seen.")
        XCTAssertEqual(objects.confidence?.level, .confirmed,
                       "Coverage must not weaken the confidence of an observation.")

        let coverage = try XCTUnwrap(band.statements.first { $0.text == "Processes inspected" })
        XCTAssertEqual(coverage.value, "4 of 5")
        XCTAssertNil(coverage.confidence,
                     "Coverage is not a confidence and must not be given one.")
        XCTAssertTrue(try XCTUnwrap(coverage.limitation).contains("does not weaken any observation"))
    }

    func testCompleteCoverageDoesNotAddACoverageRow() throws {
        let band = try XCTUnwrap(runtime(processes: 3, objects: 9).build().band(.rightNow))
        XCTAssertNil(band.statements.first { $0.text == "Processes inspected" },
                     "Nothing to qualify when everything answered.")
    }

    // MARK: Confidence and limitation rules

    func testAStatementIsNeverMoreConfidentThanItsSource() {
        let statement = OverviewStatement("x", value: "1", source: .openFiles,
                                          confidence: Confidence.observed("read", by: .openFiles))
        XCTAssertEqual(statement.confidence?.level, .confirmed)
        XCTAssertEqual(Confidence(evidence: statement.confidence!.evidence)?.level, .confirmed,
                       "The level is what the shared derivation makes of the evidence.")
    }

    func testAStatementWithoutEvidenceCarriesNoConfidence() {
        let statement = OverviewStatement("Private-data use", source: .privacy,
                                          limitation: "Not monitored.", standing: .absent)
        XCTAssertNil(statement.confidence)
        XCTAssertNotNil(statement.limitation, "An absent statement still explains itself.")
    }

    // MARK: Reach wording

    func testEntitlementsAreSummarisedRatherThanListed() throws {
        var subject = builder()
        subject.entitlements = Self.entitlements(components: 10, withEntitlements: 10,
                                                 perComponent: 17, groups: 2, keychain: 36,
                                                 temporary: 20)
        let band = try XCTUnwrap(subject.build().band(.reach))
        let row = try XCTUnwrap(band.statements.first { $0.text.contains("Entitlements") })
        XCTAssertEqual(row.value, "228 · 192 distinct")
        let limitation = try XCTUnwrap(row.limitation)
        XCTAssertTrue(limitation.contains("2 application groups"))
        XCTAssertTrue(limitation.contains("36 keychain groups"))
        XCTAssertTrue(limitation.contains("20 temporary exceptions"))
        XCTAssertEqual(band.statements.count, 1, "A summary, not 229 rows.")
    }

    func testNoReachStatementClaimsAGrantOrAnAction() throws {
        var subject = builder()
        subject.entitlements = Self.entitlements(components: 5, withEntitlements: 3,
                                                 perComponent: 2, groups: 0, keychain: 0,
                                                 temporary: 0)
        let band = try XCTUnwrap(subject.build().band(.reach))
        for statement in band.statements {
            let words = "\(statement.text) \(statement.limitation ?? "")".lowercased()
            for claim in ["was granted", "has permission to", "accessed", "has used"] {
                XCTAssertFalse(words.contains(claim), "“\(statement.text)” claims a grant or use.")
            }
        }
    }

    /// The entitlement summary carries a `securityRelevant` count. It is deliberately not shown,
    /// because a number under that name reads as a risk score.
    func testTheSecurityRelevantCountIsNeverSurfaced() throws {
        var subject = builder()
        subject.entitlements = Self.entitlements(components: 5, withEntitlements: 4,
                                                 perComponent: 9, groups: 1, keychain: 2,
                                                 temporary: 3)
        for statement in subject.build().statements {
            let words = "\(statement.text) \(statement.value ?? "") \(statement.limitation ?? "")"
            XCTAssertFalse(words.lowercased().contains("security relevant"))
            XCTAssertFalse(words.lowercased().contains("securityrelevant"))
        }
    }

    /// Three statements a reader could misread in ten seconds, each answered where it is read.
    func testTheMostMisreadableStatementsCarryTheirCaveat() throws {
        var subject = builder()
        subject.signature = Self.signature()
        subject.entitlements = Self.entitlements(components: 3, withEntitlements: 3,
                                                 perComponent: 4, groups: 1, keychain: 1,
                                                 temporary: 1)
        let overview = subject.build()

        let seal = try XCTUnwrap(overview.statements.first { $0.text == "Seal" })
        XCTAssertTrue(try XCTUnwrap(seal.limitation)
            .contains("Nothing follows from it about what the application does."),
                      "“Valid” is the word most likely to be read as “safe”.")

        // The breakdown is extra, not instead: the caveat survives on the applications that
        // carry hundreds of entitlements.
        let entitlements = try XCTUnwrap(overview.statements.first { $0.text.contains("Entitlements") })
        let limitation = try XCTUnwrap(entitlements.limitation)
        XCTAssertTrue(limitation.hasPrefix("An entitlement is a capability the signature carries, not an action."))
        XCTAssertTrue(limitation.contains("1 application group"))
    }

    func testARemovedNameDoesNotSayWhoRemovedIt() throws {
        var subject = runtime(processes: 1, objects: 0)
        subject.openFiles = Self.deletedButOpen()
        let band = try XCTUnwrap(subject.build().band(.rightNow))
        let statement = try XCTUnwrap(band.statements.first { $0.text.contains("last name was removed") })
        XCTAssertTrue(try XCTUnwrap(statement.limitation)
            .contains("does not say which process removed the name"))
    }

    // MARK: Make-up

    /// The mockup truncated the component breakdown and hid the unusual component. It is now
    /// wrapped across lines instead.
    func testComponentKindsAreWrappedRatherThanTruncated() {
        let lines = ApplicationOverviewBuilder.componentBreakdown(Self.components([
            ("Executable", 43), ("Framework", 4), ("Helper Application", 4),
            ("XPC Service", 1), ("App Extension", 1),
        ]))
        XCTAssertEqual(lines.count, 2, "Three kinds per line, so the tail survives.")
        let joined = lines.joined(separator: " ")
        XCTAssertTrue(joined.contains("1 xpc service"), "The rarest kind must not be cut off.")
        XCTAssertTrue(joined.contains("1 app extension"))
        XCTAssertFalse(joined.contains("…"))
    }

    func testComponentBreakdownIsOrderedByFrequencyThenName() {
        let lines = ApplicationOverviewBuilder.componentBreakdown(Self.components([
            ("Framework", 2), ("Executable", 9), ("Plug-in", 2),
        ]))
        XCTAssertEqual(lines.first, "9 executable · 2 framework · 2 plug-in")
    }

    /// Two inspectors count "components" over different populations, and the Overview shows both
    /// counts within a few lines of each other.
    func testTheTwoComponentCountsSayWhichPopulationEachIs() throws {
        var subject = builder()
        subject.entitlements = Self.entitlements(components: 25, withEntitlements: 14,
                                                 perComponent: 2, groups: 0, keychain: 0,
                                                 temporary: 0)
        subject.bundle = Self.bundle(components: 31)
        let statement = try XCTUnwrap(subject.build().statements
            .first { $0.text.contains("carrying their own entitlements") })
        XCTAssertEqual(statement.text, "Signed components carrying their own entitlements")
        XCTAssertEqual(statement.value, "14 of 25")
        XCTAssertTrue(try XCTUnwrap(statement.limitation).contains("smaller population"))
    }

    // MARK: Statements are whole sentences to a reader

    func testAStatementIsSpokenAsOneSentenceIncludingItsLimitation() {
        let statement = OverviewStatement(
            "Filesystem objects observed open", value: "152", source: .openFiles,
            confidence: Confidence.observed("read", by: .openFiles),
            limitation: "Not a history.", destination: .files, standing: .notable)
        let spoken = statement.accessibilityLabel
        XCTAssertTrue(spoken.hasPrefix("Filesystem objects observed open. 152"))
        XCTAssertTrue(spoken.contains("Confirmed"))
        XCTAssertTrue(spoken.hasSuffix("Not a history."),
                      "The limitation must be part of what is read out, not an aside.")
    }

    // MARK: Drill-down

    func testStatementsPointAtThePaneThatProvesThem() throws {
        let band = try XCTUnwrap(runtime(processes: 2, objects: 5, sockets: 4).build().band(.rightNow))
        let destinations = Dictionary(uniqueKeysWithValues: band.statements.map {
            ($0.text, $0.destination)
        })
        XCTAssertEqual(destinations["Processes discovered"], .live)
        XCTAssertEqual(destinations["Filesystem objects observed open"], .files)
        XCTAssertEqual(destinations["Network socket descriptors held"], .network)
    }

    /// The Overview offers what a reader will get, not what the pane is called.
    func testDrillDownsAreOfferedInTheReadersWordsRatherThanTheAppsOwn() {
        let verbs = ["View", "Explore", "Inspect", "Browse", "Find"]
        for destination in InspectionDestination.allCases {
            let invitation = destination.invitation
            XCTAssertTrue(verbs.contains { invitation.hasPrefix($0) },
                          "“\(invitation)” does not start by saying what it does.")
            for furniture in ["Inspector", "Explorer", "Anatomy"] {
                XCTAssertFalse(invitation.contains(furniture),
                               "“\(invitation)” names a pane instead of an outcome.")
            }
        }
    }

    /// The wording is presentation only. The destinations themselves keep their names, and this
    /// fails if a later edit renames the navigation model by way of the Overview.
    func testTheDestinationsThemselvesAreNotRenamed() {
        XCTAssertEqual(InspectionDestination.security.title, "Code Signature Inspector")
        XCTAssertEqual(InspectionDestination.components.title, "Component Explorer")
        XCTAssertEqual(InspectionDestination.live.title, "Live Anatomy")
        XCTAssertEqual(InspectionDestination.files.title, "Open Files")
    }

    /// A fact with nowhere deeper to go carries no destination rather than a false one.
    func testAnInformationalStatementHasNoDestination() {
        let statement = OverviewStatement("Requires macOS", value: "14.0", source: .bundle,
                                          confidence: Confidence.observed("read", by: .bundle))
        XCTAssertNil(statement.destination)
    }

    // MARK: Trust — a seal, never a verdict

    func testTheTrustBandNamesTheSignerWithoutJudgingTheApplication() throws {
        var subject = builder()
        subject.signature = Self.signature()
        let band = try XCTUnwrap(subject.build().band(.trust))

        let signer = try XCTUnwrap(band.statements.first)
        XCTAssertEqual(signer.value, "Team ABCDE12345")
        XCTAssertTrue(try XCTUnwrap(signer.limitation)
            .contains("Not a statement about what it does."))

        let spoken = band.statements.map { "\($0.text) \($0.value ?? "") \($0.limitation ?? "")" }
            .joined(separator: " ").lowercased()
        for verdict in ["safe", "unsafe", "trusted application", "risk", "score", "malicious"] {
            XCTAssertFalse(spoken.contains(verdict), "The Trust band delivers a verdict: “\(verdict)”.")
        }
    }

    /// The seal's own limitation is the statement's limitation. Nothing paraphrases it away.
    func testAnUnreadableSealCarriesTheReasonItCouldNotBeRead() throws {
        var subject = builder()
        let absence = Absence.unreadable(because: "The signature could not be read.")
        subject.signature = Self.signature(seal: .absent(absence))
        let band = try XCTUnwrap(subject.build().band(.trust))

        let seal = try XCTUnwrap(band.statements.first { $0.text == "Seal" })
        XCTAssertEqual(seal.standing, .absent)
        XCTAssertNil(seal.value, "An unreadable seal has no value to show.")
        XCTAssertNil(seal.confidence, "And nothing to be confident about.")
        XCTAssertEqual(seal.limitation, absence.explanation)
    }

    func testAnUnsandboxedApplicationSaysWhatThatMeansRatherThanThatItIsWorse() throws {
        var subject = builder()
        subject.signature = Self.signature(sandbox: .no)
        let band = try XCTUnwrap(subject.build().band(.trust))
        let sandbox = try XCTUnwrap(band.statements.first { $0.text == "App Sandbox" })
        XCTAssertEqual(sandbox.standing, .notable, "Worth reading first, which is not the same as bad.")
        XCTAssertTrue(try XCTUnwrap(sandbox.limitation).contains("no entitlement governs what it may reach"))
    }

    // MARK: Reach — capability, declaration and grant stay three things

    func testPrivacyIsStatedAsACapabilityAndNeverAsAPermission() throws {
        var subject = builder()
        subject.privacy = Self.privacy(capable: [.camera, .microphone], declared: [.camera])
        let band = try XCTUnwrap(subject.build().band(.reach))

        let reach = try XCTUnwrap(band.statements.first { $0.text.contains("able to reach") })
        XCTAssertEqual(reach.value, "2 of \(PrivacyCategory.allCases.count)")
        XCTAssertTrue(try XCTUnwrap(reach.limitation).hasPrefix("A capability, not a permission."))

        let purpose = try XCTUnwrap(band.statements.first { $0.text.contains("stated purpose") })
        XCTAssertEqual(purpose.value, "1", "A declaration is not a capability and is counted apart.")
        XCTAssertTrue(try XCTUnwrap(purpose.limitation).contains("not evidence of use"))
    }

    /// Nobody watches this, and the band says so rather than leaving a silence to be read as a no.
    func testPrivateDataUseIsStatedAsUnmonitoredRatherThanLeftOut() throws {
        var subject = builder()
        subject.privacy = Self.privacy(capable: [.camera], declared: [])
        let band = try XCTUnwrap(subject.build().band(.reach))
        let use = try XCTUnwrap(band.statements.first { $0.text == "Private-data use" })
        XCTAssertEqual(use.standing, .absent)
        XCTAssertNil(use.value)
        XCTAssertTrue(try XCTUnwrap(use.limitation)
            .contains("nothing follows from the silence in either direction"))
    }

    // MARK: Small and large applications

    func testASmallApplicationStillAnswersEveryQuestionItCan() throws {
        var subject = builder()
        subject.signature = Self.signature()
        subject.bundle = nil
        let overview = subject.build()
        XCTAssertEqual(overview.populatedBands.count, overview.bands.count,
                       "Every band says something, even if what it says is why it is empty.")
        for band in overview.bands {
            XCTAssertFalse(band.isEmpty, "\(band.kind) says nothing at all.")
        }
    }

    func testALargeApplicationIsSummarisedRatherThanEnumerated() throws {
        var subject = runtime(processes: 6, objects: 900, sockets: 120)
        subject.entitlements = Self.entitlements(components: 60, withEntitlements: 40,
                                                 perComponent: 12, groups: 3, keychain: 4,
                                                 temporary: 2)
        subject.privacy = Self.privacy(capable: [.camera, .microphone, .location, .photos],
                                       declared: [.camera, .microphone])
        subject.signature = Self.signature()
        let overview = subject.build()
        XCTAssertLessThan(overview.statements.count, 24,
                          "A portrait, not a dump: an application with 900 open files still fits.")
        let runtimeBand = try XCTUnwrap(overview.band(.rightNow))
        XCTAssertEqual(runtimeBand.statements.first { $0.text.contains("observed open") }?.value, "900")
    }

    // MARK: Fixtures

    private static func signature(seal: Determination<SignatureStatus> =
                                    .known(.valid, .observed("Fixture verified.", by: .codeSignature)),
                                  sandbox: EvidenceState = .yes) -> CodeSignatureAnatomy {
        let url = URL(fileURLWithPath: "/Applications/Fixture.app")
        return CodeSignatureAnatomy(
            url: url, name: "Fixture.app", signature: seal, signatureType: .developerID,
            signingIdentifier: "com.example.Fixture", bundleIdentifier: "com.example.Fixture",
            bundleVersion: "1.0", teamIdentifier: "ABCDE12345",
            signer: SignerIdentity(commonName: "Developer ID Application: Example",
                                   organization: "Example", organizationalUnit: "ABCDE12345",
                                   teamIdentifier: "ABCDE12345", classification: .identifiedDeveloper),
            certificates: [], secureTimestamp: nil, signingTime: nil, cms: nil, codeDirectories: [],
            codeDirectoryArchitecture: nil, cdHash: "hash", rawFlags: nil, flags: [],
            hardenedRuntime: .yes, libraryValidation: .enabled, sandbox: sandbox,
            runtimeExceptions: [], entitlements: [], rawEntitlements: nil, designatedRequirement: nil,
            requirements: [], resourceSeal: .unchecked, nestedCode: [], nestedCodeIssue: nil,
            distribution: .notarized, stapledTicket: .yes, gatekeeper: .notChecked,
            onlineTrust: .notChecked,
            verification: SignatureVerification(cryptographicIntegrity: .passed,
                                                resourceIntegrity: .passed, nestedCode: .notChecked,
                                                designatedRequirement: .passed,
                                                certificateChain: .passed, onlineTrust: .notChecked,
                                                overall: .valid),
            evidence: [], observations: [], issue: nil, inspectedAt: Date())
    }

    /// Every category, always — an area with nothing in it is an answer, so the denominator is
    /// the whole catalog rather than the areas that happened to be interesting.
    private static func privacy(capable: [PrivacyCategory],
                                declared: [PrivacyCategory]) -> PrivacyInspection {
        let categories = PrivacyCategory.allCases.map { category -> PrivacyCategorySummary in
            let evidence = PrivacyEvidence(kind: .capability, source: .codeSignature,
                                           location: ".", key: "fixture", value: nil,
                                           detail: "Fixture.")
            let capabilities = capable.contains(category)
                ? [PrivacyCapability(category: category, key: "com.example.\(category.rawValue)",
                                     displayName: category.rawValue, meaning: "Fixture.",
                                     values: [], component: ".", evidence: evidence)]
                : []
            let declarations = declared.contains(category)
                ? [PrivacyDeclaration(category: category, key: "NSFixtureUsageDescription",
                                      usageDescription: "To do the thing.",
                                      displayName: category.rawValue, variant: nil,
                                      availability: .macOS, deprecated: false,
                                      replacementKey: nil, isKnown: true, component: ".",
                                      evidence: evidence)]
                : []
            return PrivacyCategorySummary(
                category: category, declarations: declarations, capabilities: capabilities,
                permission: PrivacyPermission(category: category, state: .unknown,
                                              source: .unavailable, checkedAt: Date(), evidence: []),
                activity: PrivacyActivity(category: category, state: .notMonitored,
                                          source: .unavailable, component: nil, observedAt: nil),
                facts: [], variants: [])
        }
        return PrivacyInspection(
            url: URL(fileURLWithPath: "/Applications/Fixture.app"), name: "Fixture",
            bundleIdentifier: "com.example.Fixture", version: "1.0", categories: categories,
            components: [], manifests: [],
            aggregate: .empty, observations: [], evidence: [],
            issues: [], truncated: false, inspectedAt: Date())
    }


    /// A real inspection rather than a hand-written summary: the counts the Overview reads are
    /// computed from these entitlements, so a test that passes here is a test of the real path.
    private static func entitlements(components: Int, withEntitlements: Int, perComponent: Int,
                                     groups: Int, keychain: Int,
                                     temporary: Int) -> EntitlementsInspection {
        var parts: [EntitlementsComponent] = []
        for index in 0..<components {
            let path = index == 0 ? "." : "Contents/Helpers/Helper\(index)"
            var keys: [(String, PlistValue)] = []
            if index < withEntitlements {
                for key in 0..<perComponent {
                    keys.append(("com.example.capability.\(index).\(key)", .boolean(true)))
                }
                if index == 0 {
                    for group in 0..<groups {
                        keys.append((EntitlementCatalog.applicationGroupsKey,
                                     .array([.string("group.com.example.\(group)")])))
                    }
                    for key in 0..<keychain {
                        keys.append((EntitlementCatalog.keychainGroupsKey,
                                     .array([.string("ABCDE12345.keychain\(key)")])))
                    }
                    for exception in 0..<temporary {
                        keys.append(("\(EntitlementCatalog.temporaryExceptionPrefix)files.absolute-path.read-only\(exception)",
                                     .array([.string("/Library/Fixture\(exception)")])))
                    }
                }
            }
            let inspected = keys.map {
                EntitlementsAnalyzer.interpret(key: $0.0, value: $0.1, component: path)
            }
            parts.append(EntitlementsComponent(
                path: path, name: index == 0 ? "Fixture" : "Helper\(index)",
                kind: index == 0 ? .mainApplication : .helperApplication,
                determination: .known(inspected, .observed("Fixture read.", by: .entitlements)),
                rawEntitlements: nil, hardenedRuntime: .yes, teamIdentifier: "ABCDE12345", issue: nil))
        }
        var relationships: [EntitlementRelationship] = []
        for group in 0..<groups {
            relationships.append(relationship(.applicationGroup, "group.com.example.\(group)",
                                              key: EntitlementCatalog.applicationGroupsKey))
        }
        for key in 0..<keychain {
            relationships.append(relationship(.keychainGroup, "ABCDE12345.keychain\(key)",
                                              key: EntitlementCatalog.keychainGroupsKey))
        }
        return EntitlementsInspection(
            url: URL(fileURLWithPath: "/Applications/Fixture.app"), name: "Fixture",
            bundleIdentifier: "com.example.Fixture", version: "1.0",
            signatureTeamIdentifier: "ABCDE12345", hardenedRuntime: .yes,
            components: parts, relationships: relationships, observations: [], issues: [],
            truncated: false, inspectedAt: Date())
    }

    private static func relationship(_ kind: EntitlementRelationship.Kind, _ identifier: String,
                                     key: String) -> EntitlementRelationship {
        EntitlementRelationship(
            kind: kind, identifier: identifier, members: ["."], entitlementKey: key,
            evidence: EntitlementEvidence(source: .codeSignature, component: ".", key: key,
                                          value: identifier, detail: "Fixture."))
    }

    /// One process holding one object whose last directory entry is gone.
    private static func deletedButOpen() -> OpenFileSnapshot {
        let identity = ProcessIdentity(pid: 10, startedAt: Date(timeIntervalSince1970: 1))
        let descriptor = OpenFileDescriptor(
            process: identity, descriptor: 3, path: "/private/tmp/gone", isPathComplete: true,
            kind: .regularFile, object: FileObjectIdentity(deviceID: 1, inode: 7), linkCount: 0,
            sizeBytes: 10, access: OpenFileInspector.accessMode(0x1), observedAt: Date())
        let reading = ProcessFileReading(
            process: identity, processName: "Fixture", component: nil,
            descriptors: .known([descriptor], .observed("test", by: .openFiles)),
            observedAt: Date())
        return OpenFileSnapshot(applicationURL: URL(fileURLWithPath: "/Applications/Fixture.app"),
                                readings: [reading], startedAt: Date(), completedAt: Date())
    }

    private static func bundle(components count: Int) -> BundleAnatomy {
        let url = URL(fileURLWithPath: "/Applications/Fixture.app")
        return BundleAnatomy(
            url: url, kind: .application,
            identity: BundleIdentity(name: "Fixture", displayName: nil,
                                     bundleIdentifier: "com.example.Fixture", version: "1.0",
                                     build: "100", packageType: "APPL", signingIdentifier: nil,
                                     teamIdentifier: nil),
            metadata: nil, metadataIssue: nil, mainExecutable: nil,
            components: components([("Framework", count)]), directories: [],
            resources: BundleResourceSummary(categories: [], localizations: [],
                                             privacyManifests: [], fileCount: 400,
                                             totalBytes: 1_048_576),
            observations: [], relationships: [], runtimes: [], duplicates: [], scripts: [],
            iconPath: nil, totalBytes: 1_048_576, fileCount: 400, issues: [],
            inspectedAt: Date(), deployment: [])
    }

    private static func components(_ kinds: [(String, Int)]) -> [BundleComponent] {
        var result: [BundleComponent] = []
        for (name, count) in kinds {
            let type = BundleComponentType.allCases.first { $0.rawValue == name } ?? .executable
            for index in 0..<count {
                result.append(BundleComponent(
                    id: "\(name)-\(index)",
                    url: URL(fileURLWithPath: "/Applications/Fixture.app/\(name)\(index)"),
                    name: "\(name)\(index)", type: type, role: .unknown, bundleIdentifier: nil,
                    version: nil, executableName: nil, extensionPoint: nil, parentID: nil,
                    bytes: 10, architectures: [], declaredMinimumSystem: nil,
                    builtMinimumSystem: nil, carriesPrivacyManifest: false,
                    location: "Contents/MacOS", modifiedAt: nil, signing: nil))
            }
        }
        return result
    }
}
