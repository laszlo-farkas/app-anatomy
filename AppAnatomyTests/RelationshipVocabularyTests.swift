import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// Every relationship read as an ordinary English sentence, in both directions.
///
/// A reverse label is not decoration. "A links to B" and "B is used by A" are two claims, and the
/// second one needs the same evidence as the first. Three reverse labels failed that test and are
/// pinned here so they cannot come back.
final class RelationshipVocabularyTests: XCTestCase {
    private let moment = Date(timeIntervalSince1970: 1_700_000_000)

    /// Words that assert something this product does not observe. Checked against both labels of
    /// every type, because a type is met from either end.
    private let unsupported = [
        // behaviour
        "used", "uses", "read", "wrote", "writes", "accessed", "accesses", "calls",
        // permission and policy
        "granted", "grants", "allowed", "approved", "permitted",
        // liveness
        "active", "currently", "still",
        // security verdict
        "safe", "unsafe", "trusted", "suspicious", "secure", "risky",
    ]

    // MARK: Both directions of every emitted type

    func testNoLabelInEitherDirectionAssertsSomethingUnobserved() {
        for type in AnatomyRelationshipType.allCases {
            for (direction, label) in [("forward", type.rawValue), ("reverse", type.inverseLabel)] {
                let words = label.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                for word in unsupported {
                    XCTAssertFalse(words.contains(word),
                                   "\(type) \(direction) label \"\(label)\" asserts \"\(word)\".")
                }
            }
        }
    }

    func testEveryTypeCanBeReadFromBothEnds() {
        for type in AnatomyRelationshipType.allCases {
            XCTAssertFalse(type.rawValue.isEmpty)
            XCTAssertFalse(type.inverseLabel.isEmpty,
                           "\(type) has no reverse wording, so half its meaning is unwritten.")
        }
    }

    // MARK: The three that were wrong

    /// A load command is a declaration. The named library may never be loaded, and for an
    /// unresolved `@rpath` there may be no file at all — measured on 1Password, Visual Studio
    /// Code and Chrome, whose `linksTo` edges carry a "does not lead to a file this inspector can
    /// see" reason. "Used By" asserted runtime use of something that might not exist.
    func testALinkIsNotUse() {
        XCTAssertEqual(AnatomyRelationshipType.linksTo.rawValue, "Links To")
        XCTAssertEqual(AnatomyRelationshipType.linksTo.inverseLabel, "Linked From")
        XCTAssertFalse(AnatomyRelationshipType.linksTo.isRuntime,
                       "A load command is read from a file, not observed happening.")
    }

    /// An entitlement in a signature is what the developer sealed into it. Whether macOS grants
    /// the corresponding permission is TCC's decision, which App Anatomy never observes — and the
    /// frozen navigation keeps those apart on purpose: Entitlements is what the signature allows,
    /// Privacy is declared and not granted.
    func testAnEntitlementIsCarriedNotGranted() {
        XCTAssertEqual(AnatomyRelationshipType.hasEntitlement.rawValue, "Has Entitlement")
        XCTAssertEqual(AnatomyRelationshipType.hasEntitlement.inverseLabel, "Carried By")
        for word in ["grant", "granted", "allow", "allowed", "permission", "approved"] {
            XCTAssertFalse(AnatomyRelationshipType.hasEntitlement.inverseLabel.lowercased().contains(word),
                           "The reverse label turns a sealed key into a decision macOS makes.")
        }
    }

    /// Descriptors are inherited. Every process receives 0, 1 and 2 from its parent, and the live
    /// reading shows exactly that — Safari's sandbox broker "opens" `/dev/null` on all three.
    /// "Opened By" said which process performed the open; the evidence only ever said which
    /// process was holding it.
    func testHoldingADescriptorIsNotHavingOpenedIt() {
        XCTAssertEqual(AnatomyRelationshipType.opens.inverseLabel, "Held Open By")
        XCTAssertFalse(AnatomyRelationshipType.opens.inverseLabel.lowercased().contains("opened by"),
                       "An inherited descriptor was opened by the parent, not by this process.")
    }

    // MARK: memberOf was two relationships

    /// Entitlement-group membership is a property of the bundle. An address resolving to a
    /// hostname is something that happened during a reading. `isRuntime` belongs to the case, not
    /// to the edge, so one case could not be honest about both.
    func testGroupMembershipAndAddressNamingAreDifferentRelationships() {
        XCTAssertNotEqual(AnatomyRelationshipType.memberOf, AnatomyRelationshipType.addressOf)

        XCTAssertFalse(AnatomyRelationshipType.memberOf.isRuntime,
                       "A signed entitlement is a property of the bundle.")
        XCTAssertTrue(AnatomyRelationshipType.addressOf.isRuntime,
                      "A resolution happens at a moment and the graph has to say so.")

        XCTAssertEqual(AnatomyRelationshipType.addressOf.rawValue, "Address Of")
        XCTAssertEqual(AnatomyRelationshipType.addressOf.inverseLabel, "Address")
    }

    /// And the split has to hold where it matters: a runtime edge must carry its observation.
    func testAnAddressRelationshipCarriesWhenItWasResolved() {
        let relationship = AnatomyRelationship(
            from: "endpoint", to: "host", type: .addressOf,
            evidence: [EvidenceRecord(.hostnameResolution, from: .network,
                                      detail: "93.184.216.34 resolves to example.com.",
                                      strength: .strong)],
            observation: RelationshipObservation(at: moment))
        XCTAssertEqual(relationship.observation?.observedAt, moment)
        XCTAssertNil(relationship.observation?.heldSince,
                     "Nothing reports when the address began answering to that name.")
    }

    // MARK: Dead vocabulary stays dead

    /// Four cases were advertised and produced by nothing. Unlike `reads` and `writes` they could
    /// one day be produced truthfully, which is why they are named here rather than in the
    /// activity list: the rule is that the product does not advertise a relationship it cannot
    /// currently make, whatever the reason.
    func testTheVocabularyAdvertisesNothingItCannotProduce() {
        for word in ["Loads", "Depends On", "Shares Resource", "Launches"] {
            XCTAssertNil(AnatomyRelationshipType(rawValue: word),
                         "\(word) is in the vocabulary and nothing produces it.")
        }
        for word in ["Reads", "Writes", "Read", "Wrote", "Modified", "Accessed"] {
            XCTAssertNil(AnatomyRelationshipType(rawValue: word),
                         "\(word) claims activity, which nothing observed establishes.")
        }
    }

    /// The cases that remain are the ones with producers. If this number moves, either a producer
    /// arrived or speculative vocabulary did, and the diff should say which.
    func testEveryRemainingCaseHasAProducer() {
        let emitted: Set<AnatomyRelationshipType> = [
            .contains, .embeds, .executes, .linksTo, .signedBy, .certifiedBy, .belongsToTeam,
            .hasEntitlement, .memberOf, .addressOf, .declares, .owns, .mapsTo, .installs,
            .runningAs, .spawned, .opens, .mapsIntoAddressSpace, .connectsTo, .listensOn,
            .relatedTo,
        ]
        XCTAssertEqual(Set(AnatomyRelationshipType.allCases), emitted,
                       "A case without a producer is a claim the product cannot make.")
    }

    // MARK: Confidence still cannot rescue a label

    /// A weaker grade does not soften what a label says. "Possible · Used By" would still be an
    /// activity claim, which is why the label had to change rather than its confidence.
    func testConfidenceGradesEvidenceAndNotTheClaim() {
        for level in RelationshipConfidence.allCases {
            let text = "\(level.rawValue) \(level.explanation)".lowercased()
            for verdict in ["safe", "unsafe", "trusted", "suspicious", "risk", "score"] {
                XCTAssertFalse(text.contains(verdict), "\(level.rawValue): \(level.explanation)")
            }
        }
        XCTAssertEqual(RelationshipConfidence(evidence: []), .unknown)
    }
}
