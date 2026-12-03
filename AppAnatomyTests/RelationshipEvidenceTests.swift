import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// What a reader — including one who cannot see the screen — must be able to learn from a
/// relationship, and what they must never be allowed to conclude from it.
///
/// The inspection panes draw evidence as a symbol beside a sentence beside a provenance line.
/// The symbol is decorative and hidden, which is right, and it was carrying the one axis that can
/// reverse a reason's meaning. These tests hold the spoken form that replaced it.
final class RelationshipEvidenceTests: XCTestCase {
    private let moment = Date(timeIntervalSince1970: 1_700_000_000)
    private let later = Date(timeIntervalSince1970: 1_700_003_600)

    private func record(_ detail: String, value: String? = nil,
                        strength: EvidenceStrength = .decisive,
                        polarity: EvidencePolarity = .supports,
                        origin: EvidenceOrigin? = nil) -> EvidenceRecord {
        EvidenceRecord(.measurement, from: .runtime, detail: detail, value: value,
                       strength: strength, polarity: polarity, origin: origin)
    }

    // MARK: A reason has to say which way it points

    /// The defect: polarity reached the reader only through a symbol, and the symbol is
    /// `accessibilityHidden`. A reason arguing *against* a claim sounded exactly like one
    /// arguing for it.
    func testAReasonThatArguesAgainstSaysSoWhenSpoken() {
        let against = record("The component is signed by a different team.",
                             polarity: .contradicts).spokenDescription
        XCTAssertTrue(against.hasPrefix("Argues against this."), against)

        let qualifying = record("This resource may be used by other applications.",
                                polarity: .context).spokenDescription
        XCTAssertTrue(qualifying.hasPrefix("Qualifies this."), qualifying)
    }

    /// And the ordinary case does not announce itself, because prefixing every affirmative
    /// reason would bury the two that are not.
    func testASupportingReasonLeadsWithTheReasonItself() {
        let spoken = record("A load command names this framework.").spokenDescription
        XCTAssertTrue(spoken.hasPrefix("A load command names this framework."), spoken)
    }

    func testTheSpokenFormCarriesStrengthAndProvenance() {
        let spoken = record("The bundle physically contains it.", strength: .decisive,
                            origin: .bundleContents).spokenDescription
        XCTAssertTrue(spoken.contains("decisive on its own"), spoken)
        XCTAssertTrue(spoken.contains("from application bundle"), spoken)
    }

    /// Spoken text is read aloud, so a value the sentence already contains is noise, and a
    /// sentence that already ends in a full stop must not gain a second one.
    func testTheSpokenFormDoesNotRepeatItselfOrStutter() {
        let repeated = record("Process 58170 was launched from /bin/foo.", value: "58170")
        XCTAssertFalse(repeated.spokenDescription.contains("58170. 58170"),
                       repeated.spokenDescription)
        XCTAssertFalse(repeated.spokenDescription.contains(".."), repeated.spokenDescription)

        let added = record("The signature names a team.", value: "ABCDE12345")
        XCTAssertTrue(added.spokenDescription.contains("ABCDE12345"),
                      "A value the sentence does not carry is worth hearing.")
    }

    // MARK: Confidence is evidence strength, never a verdict on the application

    /// `Confirmed` must mean "strongly supported by what was observed", not "this application is
    /// fine". Nothing in the confidence vocabulary may read as a judgement of the software.
    func testConfidenceWordsNeverJudgeTheApplication() {
        let verdicts = ["safe", "unsafe", "trusted", "untrusted", "suspicious", "risk", "score",
                        "healthy", "dangerous", "malicious", "clean", "secure"]
        for level in RelationshipConfidence.allCases {
            let text = "\(level.rawValue) \(level.explanation)".lowercased()
            for verdict in verdicts {
                XCTAssertFalse(text.contains(verdict),
                               "\"\(verdict)\" in \(level.rawValue): \(level.explanation)")
            }
        }
    }

    /// And it is derived, never asserted — so a confidence word cannot exist without the reasons
    /// that produced it.
    func testConfidenceIsDerivedFromEvidenceAndNothingElse() {
        XCTAssertEqual(RelationshipConfidence(evidence: []), .unknown,
                       "No reasons, no confidence.")
        XCTAssertEqual(RelationshipConfidence(evidence: [record("x", strength: .decisive)]), .confirmed)
        XCTAssertEqual(RelationshipConfidence(evidence: [record("x", strength: .strong)]), .likely)
        XCTAssertEqual(RelationshipConfidence(evidence: [record("x", strength: .weak)]), .possible)
        XCTAssertEqual(
            RelationshipConfidence(evidence: [record("x", strength: .decisive, polarity: .contradicts)]),
            .unknown,
            "A reason that argues against the claim never raises confidence in it.")
    }

    // MARK: Observation time means what Step 7 established

    func testASampledRelationshipSaysWhenItWasReadAndNothingMore() throws {
        let relationship = AnatomyRelationship(
            from: "a", to: "b", type: .opens, evidence: [record("A descriptor was held on it.")],
            observation: RelationshipObservation(at: moment))
        let observation = try XCTUnwrap(relationship.observation)
        XCTAssertEqual(observation.observedAt, moment)
        XCTAssertNil(observation.heldSince,
                     "Nothing read says when the descriptor was opened, so nothing may say it.")
    }

    func testADerivedRelationshipKeepsItsReportedStartApartFromTheReading() throws {
        let relationship = AnatomyRelationship(
            from: "a", to: "b", type: .runningAs, evidence: [record("Launched from it.")],
            observation: RelationshipObservation(at: later, heldSince: moment))
        let observation = try XCTUnwrap(relationship.observation)
        XCTAssertEqual(observation.observedAt, later)
        XCTAssertEqual(observation.heldSince, moment)
        XCTAssertNotEqual(observation.observedAt, observation.heldSince)
    }

    func testStaticStructureHasNoObservationTimeAtAll() {
        let relationship = AnatomyRelationship(
            from: "a", to: "b", type: .contains, evidence: [record("It is inside the bundle.")])
        XCTAssertNil(relationship.observation)
        XCTAssertFalse(relationship.type.isRuntime)
    }

    /// The field set, so that a liveness or history flag cannot return under another name.
    func testAnObservationCarriesTwoTimesAndNothingElse() {
        let fields = Mirror(reflecting: RelationshipObservation(at: moment, heldSince: moment))
            .children.compactMap(\.label)
        XCTAssertEqual(Set(fields), ["observedAt", "heldSince"])
    }

    // MARK: The vocabulary does not grow

    /// Step 7 removed `reads` and `writes` because nothing this product observes can establish
    /// activity. Step 9 is about making what exists inspectable, not about adding to it.
    func testTheRelationshipVocabularyStillHasNoWordForActivity() {
        for word in ["Reads", "Writes", "Read", "Wrote", "Modified", "Accessed", "Used"] {
            XCTAssertNil(AnatomyRelationshipType(rawValue: word),
                         "\(word) claims activity, and nothing observed here establishes it.")
        }
    }

    /// Every type a reader can meet has both readings written down, so the inspector can always
    /// say what the edge means from either end.
    func testEveryRelationshipTypeCanBeReadFromBothEnds() {
        for type in AnatomyRelationshipType.allCases {
            XCTAssertFalse(type.rawValue.isEmpty)
            XCTAssertFalse(type.inverseLabel.isEmpty,
                           "\(type.rawValue) has no reverse wording, so half its meaning is missing.")
        }
    }

    // MARK: What the relationship does not prove

    /// The reasons themselves carry the limits. These are the two that matter most, and both
    /// were written to carry their own disclaimer rather than relying on a pane to add one.
    func testTheDescriptorReasonDeniesActivityInItsOwnWords() throws {
        let identity = ProcessIdentity(pid: 101, startedAt: moment)
        let process = RunningProcess(
            identity: identity, parentID: 1, name: "Fixture",
            executableURL: URL(fileURLWithPath: "/Applications/Fixture.app/Contents/MacOS/Fixture"),
            component: "Contents/MacOS/Fixture", classification: .main,
            ownership: .embedded(component: "Contents/MacOS/Fixture", bundleName: "Fixture.app",
                                 classification: .main))
        let descriptor = OpenFileDescriptor(
            process: identity, descriptor: 3, path: "/tmp/x.db", isPathComplete: true,
            kind: .regularFile, object: FileObjectIdentity(deviceID: 1, inode: 100),
            linkCount: 1, sizeBytes: 1, access: OpenFileInspector.accessMode(0x2),
            observedAt: moment)
        let openFiles = OpenFileSnapshot(
            applicationURL: URL(fileURLWithPath: "/Applications/Fixture.app"),
            readings: [ProcessFileReading(
                process: identity, processName: "Fixture", component: "Contents/MacOS/Fixture",
                descriptors: .known([descriptor], .observed("Read for the test.", by: .openFiles)),
                listedDescriptorCount: 1, socketDescriptorCount: 0, observedAt: moment)],
            startedAt: moment, completedAt: moment)
        let facts = RuntimeAnatomyContributor(
            processes: ProcessSnapshot(processes: [process], capturedAt: moment, issues: []),
            openFiles: openFiles,
            applicationURL: URL(fileURLWithPath: "/Applications/Fixture.app")).facts()
        let opens = try XCTUnwrap(facts.relationships.first { $0.type == .opens })
        let reason = try XCTUnwrap(opens.evidence.first)
        XCTAssertTrue(reason.detail.contains("not evidence that anything was read or written"),
                      reason.detail)
        XCTAssertTrue(reason.spokenDescription.contains("not evidence that anything was read or written"),
                      "The limit has to survive being spoken, not only being drawn.")
    }

    /// An entitlement is a capability sealed into a signature. It is not a granted permission,
    /// and the graph's own wording must not let a reader take it for one.
    func testAnEntitlementReasonDoesNotClaimAGrantedPermission() {
        let granted = ["was granted", "has permission", "is permitted to", "macOS allowed"]
        for kind in RelationshipEvidenceKind.allCases {
            let text = kind.rawValue.lowercased()
            for phrase in granted {
                XCTAssertFalse(text.contains(phrase), "\(kind.rawValue) reads as a grant.")
            }
        }
    }
}
