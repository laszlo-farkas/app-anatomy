import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The invariants of the shared Evidence, Confidence and Determination model.
///
/// These are not tests of behaviour so much as tests of what the type system is supposed to make
/// impossible. Each one names a mistake this app has actually made or could make: a zero standing
/// in for a measurement nobody took, a "Confirmed" written next to nothing, an absence reaching
/// the interface as a bare word, a pane inventing its own wording for a state that already has
/// one.
final class DeterminationTests: XCTestCase {
    /// Distinct observations, not one fact repeated: the detail carries the strength, so the
    /// de-duplication that keeps a repeated reason from being counted twice does not silently
    /// collapse a set that is meant to be several different reasons.
    private func evidence(_ strength: EvidenceStrength, detail: String? = nil,
                          polarity: EvidencePolarity = .supports) -> EvidenceRecord {
        EvidenceRecord("Test observation", from: .runtime,
                       detail: detail ?? "Observed, \(strength.rawValue.lowercased()), \(polarity.rawValue.lowercased())",
                       strength: strength, polarity: polarity)
    }

    private func encode<Value: Codable & Sendable>(_ determination: Determination<Value>) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(determination), as: UTF8.self)
    }

    // MARK: 1. Known zero is not an absence

    func testAMeasuredZeroIsNotTheSameAsNoMeasurement() throws {
        let measured = Determination<Int>.observed(0, by: .network, detail: "Counted the open sockets.")
        let missing = Determination<Int>.absent(.unavailable(because: "No counter exists."))

        XCTAssertEqual(measured.value, 0)
        XCTAssertNil(missing.value)
        XCTAssertNotEqual(measured, missing)
        XCTAssertTrue(measured.isKnown)
        XCTAssertFalse(missing.isKnown)
        // The distinction has to survive into the document, or it dies at the first export.
        XCTAssertTrue(try encode(measured).contains("\"value\":0"))
        XCTAssertFalse(try encode(missing).contains("\"value\""),
                       "An absent reading must not carry a value at all, let alone a zero.")
    }

    // MARK: 2. Known false is not unknown

    func testAMeasuredFalseIsNotTheSameAsNotKnowing() throws {
        let measured = Determination<Bool>.observed(false, by: .codeSignature,
                                                    detail: "The signature carries no such entitlement.")
        let missing = Determination<Bool>.absent(.unknown(because: "The signature could not be read."))
        XCTAssertEqual(measured.value, false)
        XCTAssertNil(missing.value)
        XCTAssertNotEqual(measured, missing)
        XCTAssertTrue(try encode(measured).contains("\"value\":false"))
        XCTAssertTrue(try encode(missing).contains("\"status\":\"Unknown\""))
    }

    func testAnEmptyListIsNotARefusedOne() {
        let empty = Determination<[String]>.observed([], by: .openFiles, detail: "The process holds none.")
        let refused = Determination<[String]>.absent(.accessRestricted(because: "The kernel refused the descriptor list."))
        XCTAssertEqual(empty.value, [])
        XCTAssertNil(refused.value)
        XCTAssertNotEqual(empty.absence?.reason, refused.absence?.reason)
    }

    // MARK: 3. Every absence explains itself

    func testEveryAbsenceCarriesAnExplanationEvenWithNothingAdded() {
        let cases: [Absence] = [
            .unknown(because: ""), .unreadable(because: ""), .accessRestricted(because: ""),
            .unavailable(because: ""), .notApplicable(because: ""), .notImplemented(because: ""),
            .notMonitored(because: ""), .availableElsewhere(.network),
        ]
        XCTAssertEqual(Set(cases.map(\.reason)), Set(Absence.Reason.allCases),
                       "Every reason is covered by this test, including any added later.")
        for absence in cases {
            XCTAssertFalse(absence.explanation.trimmingCharacters(in: .whitespaces).isEmpty,
                           "\(absence.reason) reached the interface as a bare word.")
            XCTAssertFalse(absence.label.isEmpty)
        }
        for reason in Absence.Reason.allCases {
            XCTAssertFalse(reason.framing.isEmpty, "\(reason) has no sentence of its own.")
        }
    }

    func testTheCallersOwnWordsAreAddedToTheCentralSentenceRatherThanReplacingIt() {
        let absence = Absence.unavailable(because: "macOS exposes no per-connection byte counter.")
        XCTAssertTrue(absence.explanation.hasPrefix(Absence.Reason.unavailable.framing),
                      "The shared framing comes first, so the same reason reads the same everywhere.")
        XCTAssertTrue(absence.explanation.contains("byte counter"))
    }

    // MARK: 4 and 5. Confidence comes from evidence, and only from evidence

    func testConfidenceIsDerivedFromTheStrengthOfWhatWasGathered() throws {
        XCTAssertEqual(Confidence(evidence: [evidence(.decisive)])?.level, .confirmed)
        XCTAssertEqual(Confidence(evidence: [evidence(.strong)])?.level, .likely)
        XCTAssertEqual(Confidence(evidence: [evidence(.moderate)])?.level, .possible)
        XCTAssertEqual(Confidence(evidence: [evidence(.weak)])?.level, .possible)
        // The strongest piece decides, and resemblance never adds up to certainty.
        XCTAssertEqual(Confidence(evidence: [evidence(.weak), evidence(.decisive)])?.level, .confirmed)
        XCTAssertEqual(Confidence(evidence: Array(repeating: evidence(.weak), count: 20))?.level,
                       .possible, "Twenty resemblances are still a resemblance.")
    }

    func testNothingAffirmativeMeansNoConfidenceAtAllRatherThanAWeakOne() {
        XCTAssertNil(Confidence(evidence: []),
                     "An empty argument cannot produce a confidence, so it cannot produce a known reading.")
        XCTAssertNil(Confidence(evidence: [evidence(.decisive, polarity: .contradicts)]),
                     "Decisive evidence against the claim establishes nothing in favour of it.")
        XCTAssertNil(Confidence(evidence: [evidence(.strong, polarity: .context)]),
                     "Context is relevant without being an argument, and never stands in for one.")
        // Which is what forces the caller to say what kind of absence it is instead.
        let confidence = Confidence(evidence: [])
        let determination: Determination<Int> = confidence.map { .known(1, $0) }
            ?? .absent(.unknown(because: "Nothing was gathered."))
        XCTAssertNil(determination.value)
    }

    func testACaveatIsKeptWithTheEvidenceRatherThanDiscarded() throws {
        let confidence = try XCTUnwrap(Confidence(evidence: [
            evidence(.decisive),
            evidence(.strong, detail: "Signed by another team", polarity: .contradicts),
        ]))
        XCTAssertEqual(confidence.level, .confirmed)
        XCTAssertEqual(confidence.caveats.count, 1, "What argues against a conclusion is never hidden.")
        XCTAssertTrue(confidence.hasConflict, "And the conflict itself is visible.")
    }

    // MARK: 6 and 7. The document keeps the distinction

    func testAnUnavailableReadingNeverEncodesAsZeroOrAsAnEmptyString() throws {
        let bytes = Determination<UInt64>.absent(.unavailable(because: "No counter exists."))
        let json = try encode(bytes)
        XCTAssertTrue(json.contains("\"status\":\"Unavailable\""))
        XCTAssertTrue(json.contains("\"reason\":"))
        XCTAssertFalse(json.contains("\":0"), "A zero in the document would read as a measurement.")

        let name = Determination<String>.absent(.unknown(because: "The identifier could not be read."))
        let text = try encode(name)
        XCTAssertFalse(text.contains("\"value\":\"\""),
                       "An empty string would read as a name that is genuinely blank.")
    }

    func testTheNetworkExportCarriesTrafficAsUnmeasurableRatherThanAsZero() {
        var recorder = NetworkSessionRecorder()
        recorder.ingest(NetworkSnapshot(connections: [], capturedAt: Date(timeIntervalSince1970: 1)))
        let json = NetworkExport.json(
            recorder, application: URL(fileURLWithPath: "/Applications/Fixture.app"),
            bundleIdentifier: nil, capability: .unknown,
            features: .detect(snapshot: .empty, resolvesHostnames: false), state: .stopped)
        XCTAssertTrue(json.contains("\"bytesSent\""), "The figure is named rather than omitted.")
        XCTAssertTrue(json.contains("\"status\" : \"Unavailable\""))
        XCTAssertFalse(json.contains("\"bytesSent\" : 0"))
    }

    func testADocumentRoundTripsWithoutTurningAnAbsenceIntoAValue() throws {
        let readings: [Determination<Int>] = [
            .observed(0, by: .network, detail: "Counted."),
            .absent(.unavailable(because: "No counter exists.")),
            .absent(.availableElsewhere(.network)),
            .absent(.accessRestricted(because: "Refused.",
                                      remedy: Remediation(title: "Grant Full Disk Access",
                                                          detail: "It would let the scan read this folder."))),
        ]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for reading in readings {
            let restored = try decoder.decode(Determination<Int>.self, from: try encoder.encode(reading))
            XCTAssertEqual(restored.value, reading.value)
            XCTAssertEqual(restored.absence?.reason, reading.absence?.reason)
            XCTAssertEqual(restored.absence?.destination, reading.absence?.destination)
            XCTAssertEqual(restored.absence?.remediation, reading.absence?.remediation)
        }
    }

    // MARK: 8. A remedy only where the reader can act

    func testARestrictionNobodyCanLiftOffersNoAction() {
        let hopeless = Absence.accessRestricted(
            because: "No process may read this folder, whatever permissions it holds.")
        XCTAssertNil(hopeless.remediation,
                     "A button that cannot help teaches people to ignore the ones that can.")

        let actionable = Absence.accessRestricted(
            because: "The scan could not open this folder.",
            remedy: Remediation(title: "Open Privacy & Security",
                                detail: "Full Disk Access would let the scan read it.",
                                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security")))
        XCTAssertNotNil(actionable.remediation)
        XCTAssertNotNil(actionable.remediation?.settingsURL)
        // A remedy is meaningless anywhere else, and cannot be attached there.
        XCTAssertNil(Absence.unavailable(because: "No counter exists.").remediation)
        XCTAssertNil(Absence.notMonitored(because: "Nothing is watching.").remediation)
    }

    // MARK: 9 and 10. Elsewhere is a place, not a sentence

    func testAvailableElsewhereCarriesADestinationTheInterfaceCanNavigateTo() {
        let absence = Absence.availableElsewhere(.network)
        XCTAssertEqual(absence.destination, .network)
        XCTAssertEqual(absence.destination?.title, "Network Inspector")
        XCTAssertEqual(absence.destination?.actionTitle, "Open Network Inspector")
        XCTAssertEqual(absence.label, "In Network Inspector")
        XCTAssertTrue(absence.explanation.contains("Network Inspector"))
    }

    func testThePrivacyPanesNetworkRowIsAnElsewhereRatherThanAHardcodedString() {
        let determination = PrivacyNetworkActivity.observedHosts
        let absence = determination.absence
        XCTAssertNil(determination.value, "The privacy pane counts no hosts of its own.")
        XCTAssertEqual(absence?.reason, .availableElsewhere)
        XCTAssertEqual(absence?.destination, .network,
                       "The pane navigates by value. Nothing parses a string to find the way.")
        XCTAssertNotEqual(absence?.reason, .notMonitored,
                          "App Anatomy does watch this. Saying otherwise would be false.")
    }

    // MARK: 11 and 12. One evidence model, and all three derivations still agree

    func testAllThreeConfidenceDerivationsAgreeOnTheSameEvidence() {
        // The graph and the uninstall scan kept their own confidence vocabularies while their
        // panes migrate. They now read the same records, so the three derivations must not
        // disagree — a migration nobody can check is a rewrite.
        let sets: [[EvidenceStrength]] = [
            [.decisive], [.strong], [.moderate], [.weak], [.decisive, .weak],
            [.strong, .moderate], [.weak, .weak, .weak], [],
        ]
        for strengths in sets {
            let records = strengths.enumerated().map { evidence($1, detail: "Observed \($0)") }
            let derived = Confidence(evidence: records)
            XCTAssertEqual(RelationshipConfidence(derived), RelationshipConfidence(evidence: records),
                           "The graph disagreed for \(strengths).")
            if !strengths.isEmpty {
                XCTAssertEqual(derived?.relatedFile, RelatedFile.Confidence(evidence: records),
                               "The uninstall scan disagreed for \(strengths).")
            }
        }
    }

    func testTheTwoEvidenceModelsAreNowOneType() {
        // Both spellings construct the same record. That is what "consolidated" means here:
        // not that the call sites were rewritten, but that there is one model behind them.
        let fromGraph = RelationshipEvidence(.componentIdentifier, from: .bundle,
                                             detail: "Observed", strength: .decisive)
        let fromUninstall = Evidence(kind: .componentIdentifier, description: "Observed",
                                     weight: .decisive, origin: .bundleContents)
        XCTAssertTrue(type(of: fromGraph) == EvidenceRecord.self)
        XCTAssertTrue(type(of: fromUninstall) == EvidenceRecord.self)
        XCTAssertEqual(fromGraph.kind, fromUninstall.kind,
                       "The two vocabularies already agreed on this word, and now share it.")
        XCTAssertEqual(fromGraph.strength, fromUninstall.strength)
        XCTAssertEqual(fromUninstall.origin, .bundleContents, "Provenance is kept, not flattened.")
        XCTAssertEqual(fromUninstall.source, .uninstall, "The analyzer is who looked.")
        XCTAssertNil(fromGraph.origin, "The graph states no provenance beyond its analyzer yet.")
    }

    func testTheThreeCollidingVocabularyWordsStayDistinctClaims() {
        // Found during the consolidation: three names meant different things in the two
        // vocabularies. Merging them would have silently changed what a row says.
        XCTAssertNotEqual(RelationshipEvidenceKind.teamIdentifier.rawValue,
                          UninstallEvidenceKind.teamIdentifierMatch.rawValue,
                          "Which team signed this is not the same claim as these two share a team.")
        XCTAssertNotEqual(RelationshipEvidenceKind.launchdProgram.rawValue,
                          UninstallEvidenceKind.launchdRunsApplication.rawValue)
        XCTAssertNotEqual(RelationshipEvidenceKind.identifierNamespace.rawValue,
                          UninstallEvidenceKind.bundleIdentifierNamespace.rawValue)
    }

    func testTheUninstallEvidenceKeepsWhoLookedApartFromHowTheyLooked() {
        let record = Evidence(kind: .bundleIdentifier,
                              description: "The folder is named for this application's bundle identifier.",
                              weight: .decisive, origin: .fileName)
        XCTAssertEqual(record.strength, .decisive)
        XCTAssertEqual(record.source, .uninstall, "Who looked.")
        XCTAssertEqual(record.origin, .fileName, "How they looked, kept as a value rather than a word.")
        XCTAssertEqual(record.detail, record.description)
    }

    func testTheGraphsEvidenceKeepsItsValueAndKind() {
        let record = RelationshipEvidence(.machODependency, from: .machO,
                                          detail: "The executable carries an LC_LOAD_DYLIB naming it.",
                                          value: "@rpath/Sparkle.framework/Sparkle", strength: .decisive)
        XCTAssertEqual(record.kind.rawValue, RelationshipEvidenceKind.machODependency.rawValue)
        XCTAssertEqual(record.value, "@rpath/Sparkle.framework/Sparkle")
        XCTAssertEqual(record.source, .machO)
        XCTAssertEqual(record.strength, .decisive)
    }

    // MARK: Absence is absence, not a negative answer

    func testANegativeAnswerIsAResultRatherThanAnAbsence() {
        // The invariant this whole model turns on. Empty, false, zero and "not present" are
        // things the inspection *established*. An inspector that filed them as absences would
        // be saying it failed to find out, when in fact it found out and the answer was no.
        let none = Determination<[String]>.observed([], by: .entitlements,
                                                    detail: "The signature carries no entitlements.")
        let notPresent = Determination<SigningAnswer>.observed(.unsigned, by: .codeSignature,
                                                               detail: "No signature is present.")
        XCTAssertTrue(none.isKnown)
        XCTAssertTrue(notPresent.isKnown)
        XCTAssertEqual(none.confidence?.level, .confirmed)
        XCTAssertNil(none.absence, "“No entitlements” is an answer, not a failure to answer.")
        XCTAssertNil(notPresent.absence, "“Unsigned” is an answer about signing.")
    }

    func testAnAnswerToOneQuestionIsNotManufacturedIntoAnAnswerToAnother() {
        // Unsigned code is a known fact about *signing*. It does not follow that the same code
        // has an empty entitlement list: entitlements are read from a signature, and with no
        // signature the question does not apply. Filling the representation with `[]` would
        // state something nobody established.
        let signing = Determination<SigningAnswer>.observed(.unsigned, by: .codeSignature,
                                                            detail: "No signature is present.")
        let entitlements = Determination<[String]>.absent(.notApplicable(
            because: "Entitlements are carried by a signature, and this code has none."))

        XCTAssertEqual(signing.value, .unsigned)
        XCTAssertNil(entitlements.value,
                     "An empty list here would claim the code was read and carried nothing.")
        XCTAssertEqual(entitlements.absence?.reason, .notApplicable)
        XCTAssertNotEqual(entitlements.absence?.reason, .unknown,
                          "We know exactly why there is no answer, so the reason says so.")

        // And where entitlements really were read and there were none, that is `known([])`.
        let readAndEmpty = Determination<[String]>.observed([], by: .entitlements,
                                                            detail: "The signature carries no entitlements.")
        XCTAssertNotEqual(readAndEmpty.isKnown, entitlements.isKnown,
                          "Two different answers to the same question must not collapse into one.")
    }

    private enum SigningAnswer: Equatable, Sendable, Codable {
        case signed(String)
        case unsigned
    }

    // MARK: Evidence identity

    func testTheSameFactObservedTwiceIsOneReason() throws {
        // The bundle inspector and the live session both find the same executable path. That is
        // corroboration, not two reasons, and the reader should not be shown it twice.
        let fromBundle = EvidenceRecord(.bundleExecutable, from: .bundle,
                                        detail: "The bundle declares this executable.",
                                        value: "/Applications/Fixture.app/Contents/MacOS/Fixture",
                                        strength: .decisive)
        let fromRuntime = EvidenceRecord(.bundleExecutable, from: .runtime,
                                         detail: "The running process was launched from this path.",
                                         value: "/Applications/Fixture.app/Contents/MacOS/Fixture",
                                         strength: .decisive)
        let confidence = try XCTUnwrap(Confidence(evidence: [fromBundle, fromRuntime, fromBundle]))
        XCTAssertEqual(confidence.evidence.count, 1)
        XCTAssertEqual(confidence.evidence.first?.source, .bundle,
                       "The first observation of a fact is the one kept, so the result is deterministic.")
    }

    func testRepeatingWeakEvidenceNeverAddsUpToCertainty() throws {
        let same = evidence(.weak, detail: "The folder name resembles the application.")
        let confidence = try XCTUnwrap(Confidence(evidence: Array(repeating: same, count: 12)))
        XCTAssertEqual(confidence.level, .possible)
        XCTAssertEqual(confidence.evidence.count, 1, "One fact, however many times it is repeated.")
    }

    func testContradictingAndQualifyingEvidenceNeverRaiseConfidence() {
        let contradiction = EvidenceRecord("Signed by a different team", from: .codeSignature,
                                           detail: "A different team signed this.",
                                           strength: .decisive, polarity: .contradicts)
        let context = EvidenceRecord("May be used by other applications", from: .uninstall,
                                     detail: "Something else may rely on it.",
                                     strength: .strong, polarity: .context)
        XCTAssertNil(Confidence(evidence: [contradiction, context]),
                     "Decisive evidence pointing the other way establishes nothing in favour.")

        let mixed = Confidence(evidence: [evidence(.moderate), contradiction, context])
        XCTAssertEqual(mixed?.level, .possible, "The contradiction did not raise it.")
        XCTAssertEqual(mixed?.contradictions.count, 1)
        XCTAssertEqual(mixed?.context.count, 1)
        XCTAssertEqual(mixed?.caveats.count, 2, "Everything that is not support is shown after it.")
        XCTAssertTrue(mixed?.hasConflict ?? false)
    }

    func testStrengthSaysOnlyHowMuchAndPolarityOnlyWhichWay() {
        // The point of the split. A decisive contradiction is strong evidence pointing the other
        // way; weak support is feeble evidence pointing this way. One scale could not tell them
        // apart, and told them apart wrongly.
        let decisiveAgainst = evidence(.decisive, polarity: .contradicts)
        let weakFor = evidence(.weak)
        XCTAssertEqual(decisiveAgainst.strength, .decisive)
        XCTAssertFalse(decisiveAgainst.isAffirmative)
        XCTAssertEqual(weakFor.strength, .weak)
        XCTAssertTrue(weakFor.isAffirmative)
        XCTAssertTrue(decisiveAgainst.strength < weakFor.strength,
                      "Contradiction is not weakness: this one is the stronger observation.")
        XCTAssertNil(Confidence(evidence: [decisiveAgainst]))
        XCTAssertEqual(Confidence(evidence: [weakFor])?.level, .possible)
    }

    func testTheTwoVocabulariesShareOnlyTheWordsTheyAreMeantTo() {
        // Guards the silent-resolution hazard from the other side: a comparison against the wrong
        // vocabulary can only ever be accidentally *true* if the two share a word. The overlap is
        // therefore pinned, so a rename that creates or removes one is caught here.
        let graph = Set(RelationshipEvidenceKind.allCases.map(\.rawValue))
        let uninstall = Set(UninstallEvidenceKind.allCases.map(\.rawValue))
        XCTAssertEqual(graph.intersection(uninstall), [
            "Exact bundle identifier match",
            "Shipped component identifier",
            "Name resemblance",
            "Signed by a different team",
            "May be used by other applications",
        ], "These five mean the same thing in both vocabularies. Anything else sharing a word is a collision, not a synonym.")
    }

    func testSupportAndContradictionTogetherKeepBothRatherThanSplittingTheDifference() throws {
        // A component physically inside the bundle and signed by another vendor is both things
        // at once, and neither observation is wrong. The derivation does not average them into
        // a number; it reports what the supporting evidence establishes and keeps the objection
        // where the reader can see it.
        let containment = evidence(.decisive, detail: "Physically embedded in the bundle.")
        let otherTeam = evidence(.strong, detail: "Signed by a different team.", polarity: .contradicts)
        let confidence = try XCTUnwrap(Confidence(evidence: [containment, otherTeam]))

        XCTAssertEqual(confidence.level, .confirmed, "Containment is still a fact.")
        XCTAssertTrue(confidence.hasConflict)
        XCTAssertEqual(confidence.strongestContradiction?.detail, "Signed by a different team.")
        XCTAssertEqual(confidence.evidence.count, 2, "Nothing was dropped to make the answer tidy.")
    }

    func testAContradictionCannotRaiseTheUninstallConfidenceItArguesAgainst() {
        // The regression this step nearly introduced. Direction used to live inside the strength
        // scale, so the uninstall derivation never had to ask; once a contradiction carries a
        // real magnitude, a derivation that only reads magnitude promotes it.
        let against = Evidence(kind: .signedByAnotherTeam, description: "Another team signed it.",
                               weight: .strong, origin: .signature, polarity: .contradicts)
        let forIt = Evidence(kind: .nameResemblance, description: "The name resembles the app.",
                             weight: .moderate, origin: .fileName)
        XCTAssertEqual(RelatedFile.Confidence(evidence: [forIt, against]), .possible)
        XCTAssertEqual(RelationshipConfidence(evidence: [forIt, against]), .possible)
        XCTAssertEqual(Confidence(evidence: [forIt, against])?.level, .possible)
    }

    // MARK: The reasons stay apart

    func testTheAbsenceReasonsAreNotInterchangeable() {
        // Each of these was a single "not available" in some tool somebody has used, and the
        // difference between them is the difference between a useful notice and noise.
        XCTAssertTrue(Absence.Reason.accessRestricted.isResolvable,
                      "The reader may be able to lift a restriction.")
        XCTAssertTrue(Absence.Reason.notMonitored.isResolvable, "Watching is a choice.")
        XCTAssertTrue(Absence.Reason.notImplemented.isResolvable, "We could build it.")
        XCTAssertTrue(Absence.Reason.availableElsewhere.isResolvable, "It is one click away.")
        XCTAssertFalse(Absence.Reason.unavailable.isResolvable, "Nobody can make macOS report it.")
        XCTAssertFalse(Absence.Reason.notApplicable.isResolvable, "The question does not apply.")
        XCTAssertFalse(Absence.Reason.unknown.isResolvable)
        XCTAssertFalse(Absence.Reason.unreadable.isResolvable)
        XCTAssertEqual(Set(Absence.Reason.allCases.map(\.rawValue)).count, Absence.Reason.allCases.count,
                       "Two reasons sharing a word would be two reasons nobody can tell apart.")
    }
}
