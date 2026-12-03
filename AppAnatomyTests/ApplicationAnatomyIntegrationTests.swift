import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The contributors run against a real bundle on disk, with every shape that matters in it.
///
/// Unit tests can show that the model behaves; only this can show that the inspectors actually
/// produce what the model expects of them. The fixture is built for exactly the cases that are
/// hard to find among installed applications: a dependency cycle, an install name that leads
/// nowhere, and a privacy manifest inside an embedded SDK rather than at the top of the bundle.
final class ApplicationAnatomyIntegrationTests: XCTestCase {
    private var fixture: AnatomyFixtureApplication!
    private var anatomy: ApplicationAnatomy!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try AnatomyFixtureApplication()
        let inputs = try await fixture.inputs()
        anatomy = ApplicationAnatomyEngine(url: fixture.url).assemble(inputs)
    }

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
        anatomy = nil
        try await super.tearDown()
    }

    private func entity(titled title: String, type: AnatomyEntityType? = nil) -> AnatomyEntity? {
        anatomy.entities.first { $0.title == title && (type == nil || $0.type == type) }
    }

    private func relationship(from source: AnatomyEntity, to target: AnatomyEntity,
                              type: AnatomyRelationshipType) -> AnatomyRelationship? {
        anatomy.outgoing(from: source.id).first { $0.target == target.id && $0.type == type }
    }

    // MARK: Structure

    func testTheApplicationIsTheRootAndNamesItsOwnExecutable() throws {
        let root = try XCTUnwrap(anatomy.root)
        XCTAssertEqual(root.type, .application)
        XCTAssertEqual(root.identity.bundleIdentifier, AnatomyFixtureApplication.bundleIdentifier)
        let executable = try XCTUnwrap(entity(titled: "Fixture", type: .executable))
        let edge = try XCTUnwrap(relationship(from: root, to: executable, type: .executes))
        XCTAssertEqual(edge.confidence, .confirmed)
        XCTAssertTrue(edge.evidence.contains { $0.kind == .declaredExecutable },
                      "The Info.plist naming it is the reason, not the folder it sits in.")
    }

    func testEveryKindOfEmbeddedComponentIsFoundAndHungOffTheApplication() throws {
        let root = try XCTUnwrap(anatomy.root)
        for (title, type) in [("Alpha.framework", AnatomyEntityType.framework),
                              ("Beta.framework", .framework),
                              ("Analytics.framework", .framework),
                              ("Fixture Helper.app", .helperApplication),
                              ("Sync.xpc", .xpcService),
                              ("Share.appex", .appExtension),
                              ("Fixture Launcher.app", .loginItem)] {
            let component = try XCTUnwrap(entity(titled: title, type: type), "\(title) was not found")
            let containment = anatomy.incoming(to: component.id)
                .first { $0.type == .contains || $0.type == .embeds }
            let edge = try XCTUnwrap(containment, "\(title) hangs off nothing")
            XCTAssertEqual(edge.source, root.id)
            XCTAssertEqual(edge.confidence, .confirmed)
            XCTAssertTrue(edge.evidence.contains { $0.kind == .physicalContainment })
        }
    }

    // MARK: Dependencies

    func testTheMainExecutableLinksTheFrameworksItNamesWithTheLoadCommandAsEvidence() throws {
        let executable = try XCTUnwrap(entity(titled: "Fixture", type: .executable))
        let alphaBinary = try XCTUnwrap(anatomy.entities.first {
            $0.identity.canonicalPath?.hasSuffix("Alpha.framework/Versions/A/Alpha") == true
        })
        let edge = try XCTUnwrap(relationship(from: executable, to: alphaBinary, type: .linksTo))
        XCTAssertEqual(edge.confidence, .confirmed)
        let loadCommand = try XCTUnwrap(edge.evidence.first { $0.kind == .machODependency })
        XCTAssertEqual(loadCommand.value, "@rpath/Alpha.framework/Versions/A/Alpha",
                       "The install name is quoted as it was written, not as it resolved.")
        XCTAssertTrue(edge.evidence.contains { $0.kind == .rpathResolution },
                      "How the @rpath was followed is part of the answer.")
    }

    func testAnUnresolvedDependencyIsKeptRatherThanDropped() throws {
        let unresolved = anatomy.entities(ofType: .unresolvedDependency)
        XCTAssertFalse(unresolved.isEmpty, "The name that leads nowhere is still information.")
        let missing = try XCTUnwrap(unresolved.first { $0.title.contains("Missing.framework") })
        XCTAssertEqual(missing.analysisState, .unavailable)
        let edge = try XCTUnwrap(anatomy.incoming(to: missing.id).first)
        XCTAssertTrue(edge.evidence.contains { $0.kind == RelationshipEvidenceKind.unresolved && !$0.isAffirmative },
                      "That it could not be resolved is recorded as a caveat, not hidden.")
    }

    func testAppleFrameworksAreOneCollapsedEntityRatherThanSeveralHundred() throws {
        let system = anatomy.entities(ofType: .systemDependency)
        XCTAssertEqual(system.count, 1)
        XCTAssertGreaterThanOrEqual(system[0].memberCount, 1)
        XCTAssertTrue(system[0].type.isCollapsedByDefault)
        // And out of the picture unless the reader asks for them.
        XCTAssertFalse(anatomy.filtered(by: .default).entities.contains { $0.type == .systemDependency })
        var showing = AnatomyFilter.default
        showing.includeSystemDependencies = true
        XCTAssertTrue(anatomy.filtered(by: showing).entities.contains { $0.type == .systemDependency })
    }

    func testAFrameworkExecutesItsOwnBinaryAndOnlyContainsTheOthers() throws {
        let alpha = try XCTUnwrap(entity(titled: "Alpha.framework", type: .framework))
        let executes = anatomy.outgoing(from: alpha.id).filter { $0.type == .executes }
        XCTAssertEqual(executes.count, 1)
        XCTAssertEqual(anatomy.entity(executes[0].target)?.title, "Alpha")
    }

    func testTheDependencyCycleSurvivesAssemblyAndTreeBuilding() throws {
        let alpha = try XCTUnwrap(anatomy.entities.first {
            $0.identity.canonicalPath?.hasSuffix("Alpha.framework/Versions/A/Alpha") == true
        })
        let beta = try XCTUnwrap(anatomy.entities.first {
            $0.identity.canonicalPath?.hasSuffix("Beta.framework/Versions/A/Beta") == true
        })
        XCTAssertNotNil(anatomy.outgoing(from: alpha.id).first { $0.target == beta.id })
        XCTAssertNotNil(anatomy.outgoing(from: beta.id).first { $0.target == alpha.id })
        // A tree over a cyclic graph has to terminate, and the model is not a tree.
        XCTAssertFalse(AnatomyTree.build(anatomy).isEmpty)
    }

    // MARK: Deduplication

    func testAFrameworkFoundByBothTheBundleScanAndTheLoadCommandsIsOneEntity() throws {
        let alphas = anatomy.entities.filter {
            $0.identity.canonicalPath?.hasSuffix("Contents/Frameworks/Alpha.framework") == true
        }
        XCTAssertEqual(alphas.count, 1, "One framework, however many analyzers found it.")
        XCTAssertTrue(alphas[0].sources.contains(.bundle))
        XCTAssertTrue(alphas[0].sources.contains(.machO),
                      "Both analyzers are recorded on the entity they agreed about.")
    }

    // MARK: Privacy

    func testATrackingDeclarationIsAttributedToTheSDKThatMadeItRatherThanToTheApplication() throws {
        let manifest = try XCTUnwrap(anatomy.entities(ofType: .privacyManifest).first)
        let owner = try XCTUnwrap(anatomy.incoming(to: manifest.id)
            .first { $0.type == .contains }
            .flatMap { anatomy.entity($0.source) })
        XCTAssertEqual(owner.title, "Analytics.framework",
                       "The manifest hangs off the component shipping it, not off the app.")
        XCTAssertNotEqual(owner.type, .application)

        let tracking = try XCTUnwrap(anatomy.outgoing(from: manifest.id)
            .compactMap { anatomy.entity($0.target) }
            .first { $0.title == "Tracking" })
        let chain = try XCTUnwrap(anatomy.path(from: anatomy.root!.id, to: tracking.id))
        XCTAssertGreaterThanOrEqual(chain.count, 3,
                                    "Application → framework → manifest → declaration.")
        XCTAssertTrue(anatomy.observations.contains {
            $0.title.contains("Analytics.framework carries its own privacy manifest")
        })
    }

    func testTheApplicationsOwnUsageDescriptionIsAttributedToTheApplication() throws {
        let camera = try XCTUnwrap(anatomy.entities.first {
            $0.type == .privacyDeclaration && $0.title == "Camera"
        })
        let declarer = try XCTUnwrap(anatomy.incoming(to: camera.id)
            .first { $0.type == .declares }
            .flatMap { anatomy.entity($0.source) })
        XCTAssertEqual(declarer.type, .application)
    }

    // MARK: Whole-graph behaviour

    func testEverySurvivingRelationshipCarriesAtLeastOneReason() {
        for relationship in anatomy.relationships {
            XCTAssertFalse(relationship.evidence.isEmpty,
                           "\(relationship.type.rawValue) between two entities with no reason given")
            XCTAssertFalse(relationship.reason.isEmpty)
        }
    }

    func testEveryRelationshipPointsAtEntitiesThatExist() {
        for relationship in anatomy.relationships {
            XCTAssertNotNil(anatomy.entity(relationship.source), "dangling source")
            XCTAssertNotNil(anatomy.entity(relationship.target), "dangling target")
            XCTAssertNotEqual(relationship.source, relationship.target, "self-edge")
        }
    }

    func testEveryEntityIsReachableFromTheApplication() throws {
        let root = try XCTUnwrap(anatomy.root)
        // Nothing should be marooned: an entity with no path back to the application cannot be
        // explained, and "why is this here?" is the question the graph exists to answer.
        for entity in anatomy.entities where entity.id != root.id {
            XCTAssertNotNil(anatomy.path(from: root.id, to: entity.id),
                            "\(entity.title) (\(entity.type.rawValue)) is not connected to the application")
        }
    }

    func testTheGraphIsTheSameShapeTwiceOverForTheSameApplication() async throws {
        let again = ApplicationAnatomyEngine(url: fixture.url).assemble(try await fixture.inputs())
        XCTAssertEqual(again.entities.count, anatomy.entities.count)
        XCTAssertEqual(again.relationships.count, anatomy.relationships.count)
        XCTAssertTrue(ApplicationAnatomyDiff.compare(anatomy, again).isEmpty,
                      "Ids are built from identity, so the same bundle twice is no change at all.")
    }

    func testTheMarkdownAndGraphvizExportsDescribeTheSameGraph() {
        let markdown = ApplicationAnatomyExport.markdown(anatomy)
        XCTAssertTrue(markdown.contains("# Application Anatomy — Fixture"))
        XCTAssertTrue(markdown.contains("Alpha.framework"))
        XCTAssertTrue(markdown.contains("Confidence:"), "The evidence travels with the facts.")
        let dot = ApplicationAnatomyExport.graphviz(anatomy)
        XCTAssertTrue(dot.hasPrefix("digraph ApplicationAnatomy {"))
        XCTAssertTrue(dot.hasSuffix("}"))
        XCTAssertTrue(dot.contains("cluster_Code"))
    }
}
