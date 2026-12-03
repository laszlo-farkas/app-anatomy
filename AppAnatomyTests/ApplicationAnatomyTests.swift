import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The application anatomy: one model assembled from every inspector, and the evidence on it.
///
/// The cases here are the ones the feature would be worthless without. That a framework found by
/// three analyzers becomes one entity rather than three. That a relationship's confidence is
/// derived from its evidence and cannot be set independently of it. That a resemblance never
/// reaches `confirmed` however much of it there is. That a cycle in the dependency graph does not
/// hang the tree. That one analyzer failing costs the reader that analyzer's contribution and
/// nothing else.
final class ApplicationAnatomyTests: XCTestCase {
    // MARK: Helpers

    private func entity(_ type: AnatomyEntityType, _ title: String, path: String? = nil,
                        identifier: String? = nil, source: AnatomyAnalyzer = .bundle,
                        componentID: String? = nil) -> AnatomyEntity {
        AnatomyEntity.make(type: type, title: title,
                           identity: AnatomyIdentity(canonicalPath: path, identifier: identifier,
                                                     componentID: componentID),
                           source: source)
    }

    private func evidence(_ strength: EvidenceStrength, _ kind: RelationshipEvidenceKind = .physicalContainment,
                          from source: AnatomyAnalyzer = .bundle,
                          polarity: EvidencePolarity = .supports) -> RelationshipEvidence {
        RelationshipEvidence(kind, from: source, detail: "because \(kind.rawValue)", value: nil,
                             strength: strength, polarity: polarity)
    }

    // MARK: Confidence

    func testConfidenceIsDerivedFromEvidenceAndNeverFromResemblanceAlone() {
        XCTAssertEqual(RelationshipConfidence(evidence: [evidence(.decisive)]), .confirmed)
        XCTAssertEqual(RelationshipConfidence(evidence: [evidence(.strong)]), .likely)
        XCTAssertEqual(RelationshipConfidence(evidence: [evidence(.moderate)]), .possible)
        // However many resemblances there are, they never add up to certainty. This is the rule
        // the uninstall inspector depends on, and the one a person about to delete a folder is
        // relying on without knowing it.
        let resemblances = Array(repeating: evidence(.weak, .nameResemblance), count: 8)
        XCTAssertEqual(RelationshipConfidence(evidence: resemblances), .possible)
        XCTAssertEqual(RelationshipConfidence(evidence: []), .unknown)
        // A caveat qualifies; it can never be the thing that establishes a relationship.
        XCTAssertEqual(RelationshipConfidence(evidence: [evidence(.decisive, .differentTeam, polarity: .contradicts)]), .unknown,
                       "Decisive evidence pointing the other way establishes nothing in favour.")
    }

    func testCaveatsAreKeptAndDoNotRaiseConfidence() {
        let relationship = AnatomyRelationship(
            from: "a", to: "b", type: .contains,
            evidence: [evidence(.decisive), evidence(.strong, .differentTeam, polarity: .contradicts)])
        XCTAssertEqual(relationship.confidence, .confirmed)
        XCTAssertEqual(relationship.caveats.count, 1)
        // Evidence reads strongest first, with what argues against it last rather than hidden.
        XCTAssertFalse(relationship.orderedEvidence.last?.isAffirmative ?? true)
        XCTAssertEqual(relationship.evidenceCount, 1, "A caveat is not a reason to believe.")
    }

    // MARK: Entity resolution

    func testTheSameFrameworkFoundByThreeAnalyzersBecomesOneEntity() {
        var resolver = AnatomyEntityResolver()
        let path = "/tmp/Fixture.app/Contents/Frameworks/Sparkle.framework"
        var fromBundle = entity(.framework, "Sparkle.framework", path: path, source: .bundle)
        fromBundle.add("Version", "2.5", from: .bundle)
        var fromMachO = entity(.framework, "Sparkle", path: path, source: .machO)
        fromMachO.add("Mach-O UUID", "ABC", from: .machO)
        var fromSignature = entity(.framework, "Sparkle.framework", path: path, source: .codeSignature)
        fromSignature.add("Team Identifier", "ZZZ", from: .codeSignature)

        let first = resolver.resolve(fromBundle)
        XCTAssertEqual(resolver.resolve(fromMachO), first)
        XCTAssertEqual(resolver.resolve(fromSignature), first)
        XCTAssertEqual(resolver.count, 1)

        let merged = try? XCTUnwrap(resolver.entity(first))
        XCTAssertEqual(merged?.sources, [.bundle, .machO, .codeSignature])
        XCTAssertEqual(merged?.attribute("Version"), "2.5")
        XCTAssertEqual(merged?.attribute("Team Identifier"), "ZZZ")
    }

    func testTwoCopiesOfOneFrameworkStayTwoEntities() {
        // The duplicate case: same bundle identifier, same build, two places. Collapsing them
        // would destroy the only evidence that the application ships it twice.
        var resolver = AnatomyEntityResolver()
        var left = entity(.framework, "Shared.framework", path: "/tmp/App.app/Contents/Frameworks/Shared.framework")
        left.identity.bundleIdentifier = "com.example.shared"
        left.identity.machOUUID = "SAME"
        var right = entity(.framework, "Shared.framework", path: "/tmp/App.app/Contents/PlugIns/X.appex/Contents/Frameworks/Shared.framework")
        right.identity.bundleIdentifier = "com.example.shared"
        right.identity.machOUUID = "SAME"
        XCTAssertNotEqual(resolver.resolve(left), resolver.resolve(right))
        XCTAssertEqual(resolver.count, 2)
    }

    func testAnApplicationGroupAndAKeychainGroupOfTheSameNameAreNotOneEntity() {
        var resolver = AnatomyEntityResolver()
        let group = entity(.applicationGroup, "group.com.example.shared", identifier: "group.com.example.shared")
        let keychain = entity(.keychainGroup, "group.com.example.shared", identifier: "group.com.example.shared")
        XCTAssertNotEqual(resolver.resolve(group), resolver.resolve(keychain))
    }

    func testConflictingIdentityIsReportedRatherThanResolved() {
        var resolver = AnatomyEntityResolver()
        let path = "/tmp/Fixture.app"
        var declared = entity(.application, "Fixture", path: path, source: .bundle)
        declared.add("Bundle Identifier", "com.example.declared", from: .bundle)
        var sealed = entity(.application, "Fixture", path: path, source: .codeSignature)
        sealed.add("Bundle Identifier", "com.example.sealed", from: .codeSignature)
        let id = resolver.resolve(declared)
        resolver.resolve(sealed)
        let merged = resolver.entity(id)
        XCTAssertEqual(merged?.conflicts, ["Bundle Identifier"])
        XCTAssertEqual(merged?.attributes(named: "Bundle Identifier").count, 2,
                       "Both answers survive; neither is chosen.")
    }

    // MARK: Building

    func testRelationshipsFromTwoAnalyzersMergeIntoOneWithBothReasons() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let framework = entity(.framework, "Sparkle.framework", path: "/tmp/Fixture.app/Contents/Frameworks/Sparkle.framework")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, framework], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains,
                                evidence: [evidence(.decisive, .physicalContainment, from: .bundle)]),
        ]))
        builder.add(AnatomyFacts(analyzer: .codeSignature, entities: [], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains,
                                evidence: [evidence(.moderate, .sameTeam, from: .codeSignature)]),
        ]))
        let anatomy = builder.build()
        XCTAssertEqual(anatomy.relationships.count, 1, "One edge, not two.")
        XCTAssertEqual(anatomy.relationships[0].evidence.count, 2)
        XCTAssertEqual(anatomy.relationships[0].provenance, [.bundle, .codeSignature])
    }

    func testARelationshipWithNoEvidenceIsNotRecorded() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let other = entity(.framework, "A.framework", path: "/tmp/Fixture.app/A.framework")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, other], relationships: [
            AnatomyRelationship(from: app.id, to: other.id, type: .contains, evidence: []),
        ]))
        XCTAssertTrue(builder.build().relationships.isEmpty,
                      "A bare assertion is not a relationship.")
    }

    func testOneAnalyzerFailingCostsOnlyThatAnalyzersContribution() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let framework = entity(.framework, "A.framework", path: "/tmp/Fixture.app/A.framework")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, framework], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains,
                                evidence: [evidence(.decisive)]),
        ]))
        builder.add(.failed(.privacy, "The manifest could not be read."))
        let anatomy = builder.build()
        XCTAssertEqual(anatomy.entities.count, 2)
        XCTAssertEqual(anatomy.relationships.count, 1)
        XCTAssertTrue(anatomy.isPartial)
        XCTAssertEqual(anatomy.contributions.first { $0.analyzer == .privacy }?.state, .failed)
        XCTAssertTrue(anatomy.issues.contains("The manifest could not be read."))
        XCTAssertTrue(anatomy.observations.contains { $0.title.contains("Privacy Inspector could not run") },
                      "The graph says which part of the answer is missing.")
    }

    func testAnAnalyzerThatHasNotRunIsPendingRatherThanAbsent() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        builder.expect(.uninstall)
        XCTAssertEqual(builder.build().contributions.first?.state, .pending)
    }

    // MARK: Graph behaviour

    func testAGraphCycleDoesNotHangTheTreeOrThePathFinder() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let alpha = entity(.framework, "Alpha", path: "/tmp/Fixture.app/Alpha.framework")
        let beta = entity(.framework, "Beta", path: "/tmp/Fixture.app/Beta.framework")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, alpha, beta], relationships: [
            AnatomyRelationship(from: app.id, to: alpha.id, type: .contains, evidence: [evidence(.decisive)]),
            AnatomyRelationship(from: alpha.id, to: beta.id, type: .contains, evidence: [evidence(.decisive)]),
            AnatomyRelationship(from: beta.id, to: alpha.id, type: .contains, evidence: [evidence(.decisive)]),
        ]))
        let anatomy = builder.build()
        let tree = AnatomyTree.build(anatomy)
        XCTAssertEqual(tree.count, 1)
        // The cycle closes rather than recurring: the repeat is reported, not followed.
        XCTAssertTrue(flatten(tree).contains { $0.role == .repeated })
        XCTAssertNotNil(anatomy.path(from: app.id, to: beta.id))
        XCTAssertEqual(anatomy.path(from: app.id, to: beta.id)?.count, 2)
    }

    private func flatten(_ nodes: [AnatomyTree.Node]) -> [AnatomyTree.Node] {
        nodes.flatMap { [$0] + flatten($0.children ?? []) }
    }

    func testTheExplanationTakesTheWeakestLinkInTheChain() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let group = entity(.applicationGroup, "group.com.example.shared", identifier: "group.com.example.shared")
        let container = entity(.groupContainer, "Container", path: "/tmp/Group Containers/group.com.example.shared")
        let file = entity(.file, "database.sqlite", path: "/tmp/Group Containers/group.com.example.shared/database.sqlite")
        builder.add(AnatomyFacts(analyzer: .entitlements, entities: [app, group, container, file], relationships: [
            AnatomyRelationship(from: app.id, to: group.id, type: .memberOf,
                                evidence: [evidence(.decisive, .entitlementIdentifier)]),
            AnatomyRelationship(from: group.id, to: container.id, type: .mapsTo,
                                evidence: [evidence(.decisive, .containerMapping)]),
            // The last step rests on a resemblance only.
            AnatomyRelationship(from: container.id, to: file.id, type: .contains,
                                evidence: [evidence(.weak, .nameResemblance)]),
        ]))
        let anatomy = builder.build()
        let explanation = anatomy.explain(file.id)
        XCTAssertEqual(explanation?.chain.count, 3)
        XCTAssertEqual(explanation?.confidence, .possible,
                       "Two certain steps and one resemblance is not a certain chain.")
        XCTAssertTrue(explanation?.summary.contains("group.com.example.shared") == true)
    }

    // MARK: Filtering

    func testFilteringKeepsTheApplicationAndTheThingsAMatchIsConnectedTo() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let sparkle = entity(.framework, "Sparkle.framework", path: "/tmp/Fixture.app/Sparkle.framework")
        let other = entity(.framework, "Other.framework", path: "/tmp/Fixture.app/Other.framework")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, sparkle, other], relationships: [
            AnatomyRelationship(from: app.id, to: sparkle.id, type: .contains, evidence: [evidence(.decisive)]),
            AnatomyRelationship(from: app.id, to: other.id, type: .contains, evidence: [evidence(.decisive)]),
        ]))
        let anatomy = builder.build()
        var filter = AnatomyFilter.default
        filter.search = "sparkle"
        let narrowed = anatomy.filtered(by: filter)
        XCTAssertTrue(narrowed.entities.contains { $0.id == sparkle.id })
        XCTAssertTrue(narrowed.entities.contains { $0.id == app.id }, "A hit arrives with what it hangs off.")
        XCTAssertFalse(narrowed.entities.contains { $0.id == other.id })
    }

    func testTheConfidenceFilterHidesWeakerRelationshipsAndNothingElse() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let certain = entity(.framework, "A", path: "/tmp/Fixture.app/A.framework")
        let guessed = entity(.file, "Maybe", path: "/tmp/Library/Maybe")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, certain, guessed], relationships: [
            AnatomyRelationship(from: app.id, to: certain.id, type: .contains, evidence: [evidence(.decisive)]),
            AnatomyRelationship(from: app.id, to: guessed.id, type: .relatedTo,
                                evidence: [evidence(.weak, .nameResemblance, from: .uninstall)]),
        ]))
        let anatomy = builder.build()
        var filter = AnatomyFilter.default
        filter.minimumConfidence = .confirmed
        let narrowed = anatomy.filtered(by: filter)
        XCTAssertEqual(narrowed.relationships.count, 1)
        XCTAssertEqual(narrowed.relationships.first?.confidence, .confirmed)
    }

    func testFocusNarrowsToTheNeighbourhoodAtTheChosenDepth() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let framework = entity(.framework, "A", path: "/tmp/Fixture.app/A.framework")
        let binary = entity(.executable, "A", path: "/tmp/Fixture.app/A.framework/Versions/A/A")
        let team = entity(.team, "ABCDE12345", identifier: "ABCDE12345")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, framework, binary, team], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains, evidence: [evidence(.decisive)]),
            AnatomyRelationship(from: framework.id, to: binary.id, type: .executes, evidence: [evidence(.decisive)]),
            AnatomyRelationship(from: binary.id, to: team.id, type: .belongsToTeam, evidence: [evidence(.decisive)]),
        ]))
        let anatomy = builder.build()
        var filter = AnatomyFilter.default
        filter.focus = framework.id
        filter.depth = 1
        let narrowed = anatomy.filtered(by: filter)
        XCTAssertTrue(narrowed.entities.contains { $0.id == binary.id })
        XCTAssertFalse(narrowed.entities.contains { $0.id == team.id }, "Two hops away, at depth one.")
    }

    // MARK: Export and comparison

    func testJSONCarriesTheEvidenceAndNotOnlyTheVerdict() throws {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let framework = entity(.framework, "Sparkle.framework", path: "/tmp/Fixture.app/Sparkle.framework")
        builder.add(AnatomyFacts(analyzer: .machO, entities: [app, framework], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .linksTo, evidence: [
                RelationshipEvidence(.machODependency, from: .machO,
                                     detail: "The main executable carries a load command for it.",
                                     value: "@rpath/Sparkle.framework/Versions/B/Sparkle",
                                     strength: .decisive),
            ]),
        ]))
        let json = ApplicationAnatomyExport.json(builder.build())
        XCTAssertTrue(json.contains("\"confidence\" : \"Confirmed\""))
        XCTAssertTrue(json.contains("@rpath/Sparkle.framework/Versions/B/Sparkle"))
        XCTAssertTrue(json.contains("Mach-O Analyzer"))
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertNotNil(object?["nodes"])
        XCTAssertNotNil(object?["relationships"])
    }

    func testSnapshotComparisonNamesWhatChanged() {
        func build(_ extra: [AnatomyEntity], _ relationships: [AnatomyRelationship]) -> ApplicationAnatomy {
            var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", version: "1.4",
                                                                       path: "/tmp/Fixture.app"))
            let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
            builder.add(AnatomyFacts(analyzer: .bundle, entities: [app] + extra, relationships: relationships))
            return builder.build()
        }
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let analytics = entity(.framework, "Analytics.framework", path: "/tmp/Fixture.app/Analytics.framework")
        let before = build([], [])
        let after = build([analytics], [
            AnatomyRelationship(from: app.id, to: analytics.id, type: .linksTo,
                                evidence: [evidence(.decisive, .machODependency, from: .machO)]),
        ])
        let diff = ApplicationAnatomyDiff.compare(before, after)
        XCTAssertFalse(diff.isEmpty)
        XCTAssertEqual(diff.addedEntities.map(\.title), ["Analytics.framework"])
        XCTAssertEqual(diff.addedRelationships.count, 1)
        XCTAssertTrue(diff.removedEntities.isEmpty)
    }

    func testAnUnchangedApplicationComparesAsUnchanged() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let framework = entity(.framework, "A", path: "/tmp/Fixture.app/A.framework")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, framework], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains, evidence: [evidence(.decisive)]),
        ]))
        let anatomy = builder.build()
        // Ids are built from identity rather than from display name, so the same inputs twice
        // must compare as no change at all.
        XCTAssertTrue(ApplicationAnatomyDiff.compare(anatomy, anatomy).isEmpty)
    }

    func testTheSnapshotSurvivesARoundTrip() throws {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let app = entity(.application, "Fixture", path: "/tmp/Fixture.app")
        let framework = entity(.framework, "A", path: "/tmp/Fixture.app/A.framework")
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, framework], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains, evidence: [evidence(.decisive)]),
        ]))
        let snapshot = ApplicationAnatomySnapshot(builder.build())
        let data = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(ApplicationAnatomySnapshot.self, from: data).anatomy
        XCTAssertEqual(restored.entities.count, 2)
        XCTAssertEqual(restored.relationships.first?.confidence, .confirmed)
        XCTAssertTrue(ApplicationAnatomyDiff.compare(builder.build(), restored).isEmpty)
    }
}
