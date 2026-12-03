import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class AnatomyGraphTests: XCTestCase {
    private func node(_ path: String, _ kind: AnatomyNode.Kind, bytes: Int64,
                      architectures: [String] = []) -> AnatomyNode {
        AnatomyNode(id: path, url: URL(fileURLWithPath: "/tmp/Test.app/\(path)"), kind: kind,
                    bytes: bytes, architectures: architectures, children: nil)
    }

    private func report(_ components: [AnatomyNode], executable: String? = "Test") -> AnatomyReport {
        // The builder reads components from the root's children, as the real engine produces.
        let contents = AnatomyNode(id: "Contents", url: URL(fileURLWithPath: "/tmp/Test.app/Contents"),
                                   kind: .directory, bytes: 0, architectures: [], children: components)
        let root = AnatomyNode(id: ".", url: URL(fileURLWithPath: "/tmp/Test.app"), kind: .application,
                               bytes: 4096, architectures: [], children: [contents])
        // Built conditionally: `nil as Any` becomes NSNull, which no plist can hold.
        var info: [String: Any] = ["CFBundleIdentifier": "com.example.Test"]
        if let executable { info["CFBundleExecutable"] = executable }
        let metadata = try! BundleMetadata.parse(
            PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
        return AnatomyReport(root: root, metadata: metadata, metadataIssue: nil, modificationDate: nil,
                             fileCount: components.count, issues: [], inspectedAt: Date())
    }

    func testComponentsAreGroupedAndTheMainExecutableStandsAlone() throws {
        let graph = AnatomyGraph.build(from: report([
            node("Contents/MacOS/Test", .executable, bytes: 900),
            node("Contents/MacOS/Updater", .executable, bytes: 100),
            node("Contents/Frameworks/A.framework", .framework, bytes: 500),
            node("Contents/XPCServices/Sync.xpc", .xpcService, bytes: 300),
        ]))

        let titles = graph.categories.map(\.title)
        XCTAssertEqual(titles.first, AnatomyGraph.Category.mainExecutable,
                       "The declared executable is presented before the grouped categories.")
        XCTAssertEqual(Set(titles), ["Main Executable", "XPC Services", "Frameworks", "Other Executables"])

        // The main executable must not also appear among the other executables.
        let others = try XCTUnwrap(graph.categories.first { $0.title == "Other Executables" })
        XCTAssertEqual(others.memberCount, 1)
        XCTAssertEqual(graph.children(of: others).map(\.title), ["Updater"])
    }

    func testEveryCategoryHangsOffTheApplicationAndEveryComponentOffItsCategory() throws {
        let graph = AnatomyGraph.build(from: report([
            node("Contents/MacOS/Test", .executable, bytes: 10),
            node("Contents/Frameworks/A.framework", .framework, bytes: 20),
        ]))
        let root = try XCTUnwrap(graph.root)

        XCTAssertEqual(Set(graph.children(of: root).map(\.role)), [.category])
        for category in graph.categories {
            let children = graph.children(of: category)
            XCTAssertFalse(children.isEmpty, "\(category.title) must not be an empty branch.")
            XCTAssertTrue(children.allSatisfy { $0.role == .component || $0.role == .overflow })
        }
        // Nothing is orphaned: every node except the application has exactly one parent.
        for node in graph.nodes where node.role != .application {
            XCTAssertEqual(graph.edges.count { $0.to == node.id }, 1, "\(node.title) has one parent.")
        }
    }

    /// A component's key is the bundle-relative id, which is what the inspector selects.
    func testComponentKeysAreBundleRelativeNodeIdentifiers() throws {
        let graph = AnatomyGraph.build(from: report([
            node("Contents/MacOS/Test", .executable, bytes: 10),
            node("Contents/Frameworks/A.framework", .framework, bytes: 20),
        ]))
        let framework = try XCTUnwrap(graph.nodes.first { $0.title == "A.framework" })
        XCTAssertEqual(framework.componentID, "Contents/Frameworks/A.framework")
        XCTAssertNil(graph.categories.first?.componentID, "A grouping node selects nothing.")
    }

    /// A bundle with thousands of components stays bounded, and says what it left out.
    func testOversizedCategoryKeepsTheBiggestAndCountsTheRest() throws {
        let many = (1...50).map { node("Contents/Frameworks/F\($0).framework", .framework, bytes: Int64($0)) }
        let graph = AnatomyGraph.build(from: report(many, executable: nil), maximumPerCategory: 10)
        let frameworks = try XCTUnwrap(graph.categories.first { $0.title == "Frameworks" })
        let children = graph.children(of: frameworks)

        XCTAssertEqual(children.count { $0.role == .component }, 10)
        let overflow = try XCTUnwrap(children.first { $0.role == .overflow })
        XCTAssertEqual(overflow.memberCount, 40)
        XCTAssertEqual(overflow.title, "40 more")
        // Biggest first, so the ten drawn are F50 down to F41.
        XCTAssertEqual(children.filter { $0.role == .component }.map(\.title).first, "F50.framework")
        XCTAssertEqual(frameworks.memberCount, 50, "The category still reports its true size.")
        XCTAssertEqual(frameworks.bytes, many.reduce(0) { $0 + $1.bytes },
                       "Category bytes cover every member, drawn or not.")
    }

    /// Asking for a category in full draws every member and drops its overflow node.
    func testExpandingACategoryDrawsAllOfIt() throws {
        let many = (1...50).map { node("Contents/Frameworks/F\($0).framework", .framework, bytes: Int64($0)) }
        let report = report(many, executable: nil)

        let bounded = AnatomyGraph.build(from: report, maximumPerCategory: 10)
        let boundedCategory = try XCTUnwrap(bounded.categories.first { $0.title == "Frameworks" })
        XCTAssertEqual(bounded.children(of: boundedCategory).count { $0.role == .component }, 10)
        XCTAssertEqual(bounded.overflow(for: boundedCategory)?.subtitle, "Show all",
                       "An overflow that can still be opened must say so.")

        let expanded = AnatomyGraph.build(from: report, maximumPerCategory: 10,
                                          fullyExpanded: ["Frameworks"])
        let expandedCategory = try XCTUnwrap(expanded.categories.first { $0.title == "Frameworks" })
        XCTAssertEqual(expanded.children(of: expandedCategory).count { $0.role == .component }, 50)
        XCTAssertNil(expanded.overflow(for: expandedCategory), "Nothing is held back any more.")
        // Expanding one category leaves the others as they were.
        XCTAssertEqual(expanded.categories.count, bounded.categories.count)
    }

    /// A category too large to draw keeps an overflow that admits clicking again cannot help.
    func testExpansionStillRespectsTheDrawingCeiling() throws {
        let many = (1...300).map { node("Contents/Frameworks/F\($0).framework", .framework, bytes: Int64($0)) }
        let graph = AnatomyGraph.build(from: report(many, executable: nil), maximumPerCategory: 10,
                                       fullyExpanded: ["Frameworks"], expandedMaximum: 100)
        let category = try XCTUnwrap(graph.categories.first { $0.title == "Frameworks" })

        XCTAssertEqual(graph.children(of: category).count { $0.role == .component }, 100)
        let overflow = try XCTUnwrap(graph.overflow(for: category))
        XCTAssertEqual(overflow.memberCount, 200)
        XCTAssertEqual(overflow.subtitle, "Too many to draw")
        XCTAssertEqual(category.memberCount, 300, "The category still reports its true size.")
    }

    func testBundleWithoutComponentsProducesAnEmptyGraph() {
        let graph = AnatomyGraph.build(from: report([], executable: nil))
        XCTAssertTrue(graph.isEmpty)
        XCTAssertNotNil(graph.root, "The application itself is still present.")
        XCTAssertTrue(graph.edges.isEmpty)
    }

    func testNodeIdentitiesCannotCollideAcrossRoles() {
        // A category named like a path must not collide with a component of that path.
        let graph = AnatomyGraph.build(from: report([
            node("Frameworks", .framework, bytes: 1),
        ], executable: nil))
        XCTAssertEqual(Set(graph.nodes.map(\.id)).count, graph.nodes.count)
    }
}
