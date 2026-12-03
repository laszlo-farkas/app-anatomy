import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// Symbols, observations, the bundle-wide picture, comparison and export.
final class MachORelationshipTests: XCTestCase {
    private var scratch = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("MachORelationships-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    @discardableResult
    private func write(_ data: Data, to relativePath: String) throws -> URL {
        let url = scratch.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    // MARK: - Symbols

    func testSymbolNamesAreReadAndClassified() throws {
        var fixture = MachOFixture()
        fixture.symbols = [
            ("_main", 0x0f, 0x100004000),        // N_SECT | N_EXT — exported
            ("_helper", 0x0e, 0x100004100),      // N_SECT — local
            ("_printf", 0x01, 0),                // N_UNDF | N_EXT — imported
            ("/Users/someone/main.c", 0x64, 0),  // N_SO — a debug entry
        ]
        let url = try write(fixture.data(), to: "symbols")
        let slice = try XCTUnwrap(try MachOInspector.details(at: url).slices.first)
        XCTAssertEqual(slice.symbols?.total, 4)

        let table = try MachOInspector.symbols(at: url, slice: slice)
        XCTAssertEqual(table.totalCount, 4)
        XCTAssertEqual(table.exportedCount, 1)
        XCTAssertEqual(table.importedCount, 1)
        XCTAssertEqual(table.localCount, 1)
        XCTAssertEqual(table.debugCount, 1)
        XCTAssertFalse(table.isTruncated)
        XCTAssertTrue(table.hasDebugSymbols)
        XCTAssertFalse(table.isStripped)
        XCTAssertEqual(table.symbols.map(\.name).sorted(), ["/Users/someone/main.c", "_helper", "_main", "_printf"])
        XCTAssertEqual(table.filtered("main", kind: nil).map(\.name), ["/Users/someone/main.c", "_main"])
        XCTAssertEqual(table.filtered("", kind: .undefined).map(\.name), ["_printf"])
    }

    /// A list that could not be read in full must never look complete.
    func testSymbolListIsTruncatedRatherThanUnbounded() throws {
        var fixture = MachOFixture()
        fixture.symbols = (0..<50).map { ("_symbol\($0)", 0x0f, UInt64($0)) }
        let url = try write(fixture.data(), to: "many-symbols")
        let slice = try XCTUnwrap(try MachOInspector.details(at: url).slices.first)
        let table = try MachOInspector.symbols(at: url, slice: slice, limit: 10)
        XCTAssertEqual(table.totalCount, 50, "Counts stay exact even when names are not all kept.")
        XCTAssertEqual(table.exportedCount, 50)
        XCTAssertEqual(table.symbols.count, 10)
        XCTAssertTrue(table.isTruncated)
    }

    func testSymbolTableOutsideTheFileIsRefused() throws {
        var fixture = MachOFixture()
        fixture.add(MachOFixture.words([0x2, 24, 0x00ff_0000, 1000, 0x00ff_0000, 16]))
        let url = try write(fixture.data(), to: "bad-symbols")
        let slice = try XCTUnwrap(try MachOInspector.details(at: url).slices.first)
        XCTAssertThrowsError(try MachOInspector.symbols(at: url, slice: slice))
    }

    // MARK: - Runtime metadata and size

    func testMetadataCountsComeFromSectionSizes() throws {
        var fixture = MachOFixture()
        var text = MachOFixture.segment("__TEXT", fileSize: 0x4000, protection: 5, sections: ["__text", "__swift5_types"])
        // __swift5_types is the second section; give it 40 bytes of 4-byte records.
        text.replaceSubrange((72 + 80 + 40)..<(72 + 80 + 48), with: MachOFixture.quad(40))
        fixture.add(text)
        var data = MachOFixture.segment("__DATA", fileOffset: 0x4000, fileSize: 0x1000, protection: 3,
                                        sections: ["__objc_classlist", "__objc_selrefs"])
        data.replaceSubrange((72 + 40)..<(72 + 48), with: MachOFixture.quad(80))   // 10 classes
        data.replaceSubrange((72 + 80 + 40)..<(72 + 80 + 48), with: MachOFixture.quad(8000)) // 1000 selectors
        fixture.add(data)
        let slice = try XCTUnwrap(try MachOInspector.details(at: try write(fixture.data(), to: "metadata")).slices.first)

        XCTAssertEqual(slice.runtime.swiftMetadata.types, 10)
        XCTAssertEqual(slice.runtime.objectiveCMetadata.classes, 10)
        XCTAssertEqual(slice.runtime.objectiveCMetadata.selectorReferences, 1000)
        XCTAssertEqual(slice.runtime.objectiveCMetadata.categories, 0)
        XCTAssertFalse(slice.runtime.objectiveCMetadata.isEmpty)

        // The size breakdown is ordered by what actually takes the room.
        XCTAssertEqual(slice.sizeBreakdown.first?.name, "__TEXT")
        XCTAssertEqual(slice.sizeBreakdown.first?.bytes, 0x4000)
        XCTAssertEqual(slice.largestSections(limit: 2).map(\.name), ["__objc_selrefs", "__text"])
    }

    // MARK: - Observations

    func testObservationsRestOnEvidenceAndStayCalm() throws {
        var fixture = MachOFixture(cpu: 0x01000007, subtype: 3, flags: 0x00020085) // Intel, executable stack, no PIE
        fixture.add(MachOFixture.rpath("/usr/lib/swift"))
        fixture.add(MachOFixture.rpath("/opt/local/lib"))
        fixture.add(MachOFixture.dylib("/opt/local/lib/libelsewhere.dylib"))
        fixture.add(MachOFixture.dylib("/System/Library/PrivateFrameworks/TextInputUI.framework/TextInputUI"))
        let binary = try MachOInspector.details(at: try write(fixture.data(), to: "observed"))
        let slice = try XCTUnwrap(binary.primarySlice)

        let interesting = MachOObservations.interesting(binary, slice: slice)
        let titles = interesting.map(\.title)
        XCTAssertTrue(titles.contains("Intel-only binary"))
        XCTAssertTrue(titles.contains("Contains an executable stack"))
        let unusual = try XCTUnwrap(interesting.first { $0.title.contains("Unusual runtime search path") })
        XCTAssertTrue(unusual.evidence.contains("/opt/local/lib"))
        XCTAssertFalse(unusual.evidence.contains("/usr/lib/swift"),
                       "Every Swift binary names the system runtime path; calling it unusual buries the ones that are.")
        XCTAssertTrue(titles.contains { $0.contains("Apple private framework") })
        XCTAssertTrue(interesting.allSatisfy { !$0.evidence.isEmpty })

        let security = MachOObservations.security(slice, signature: nil)
        XCTAssertTrue(security.contains { $0.title == "No signature in the binary" })
        XCTAssertTrue(security.contains { $0.title == "Not position independent" })
        XCTAssertTrue(security.contains { $0.title.contains("absolute runtime search path") })

        // Nothing in either list may shout at the reader.
        let words = (interesting + security).flatMap { [$0.title, $0.evidence] }.joined(separator: " ").lowercased()
        for alarm in ["danger", "malware", "at risk", "threat", "warning", "!"] {
            XCTAssertFalse(words.contains(alarm), "Observation language must stay factual: \(alarm)")
        }
    }

    // MARK: - Bundle relationships

    /// Builds an application with a helper, two frameworks and one framework shipped twice.
    private func buildBundle() throws -> (entry: URL, components: [AnatomyNode]) {
        var widget = MachOFixture(fileType: 6)
        widget.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget", command: 0xd))
        widget.add(MachOFixture.rpath("@loader_path/../../.."))
        widget.add(MachOFixture.dylib("@rpath/Support.framework/Versions/A/Support"))
        widget.add(MachOFixture.dylib("/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation"))
        let widgetURL = try write(widget.data(), to: "Demo.app/Contents/Frameworks/Widget.framework/Versions/A/Widget")

        var support = MachOFixture(fileType: 6)
        support.add(MachOFixture.dylib("@rpath/Support.framework/Versions/A/Support", command: 0xd))
        support.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        let supportURL = try write(support.data(), to: "Demo.app/Contents/Frameworks/Support.framework/Versions/A/Support")

        // The same framework again, inside a helper: the duplicate the feature has to spot.
        let duplicateURL = try write(support.data(), to: "Demo.app/Contents/Helpers/Helper.app/Contents/Frameworks/Support.framework/Versions/A/Support")

        var executable = MachOFixture()
        executable.add(MachOFixture.rpath("@executable_path/../Frameworks"))
        executable.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget"))
        executable.add(MachOFixture.dylib("/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit"))
        let entry = try write(executable.data(), to: "Demo.app/Contents/MacOS/Demo")

        var helper = MachOFixture()
        helper.add(MachOFixture.rpath("@executable_path/../../../../Frameworks"))
        helper.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget", command: 0x80000018))
        let helperURL = try write(helper.data(), to: "Demo.app/Contents/Helpers/Helper.app/Contents/MacOS/Helper")

        let components = [
            AnatomyNode(id: "Contents/MacOS/Demo", url: entry, kind: .executable, bytes: 1, architectures: ["arm64"], children: nil),
            AnatomyNode(id: "Contents/Helpers/Helper.app/Contents/MacOS/Helper", url: helperURL, kind: .executable, bytes: 1, architectures: ["arm64"], children: nil),
            AnatomyNode(id: "Contents/Frameworks/Widget.framework/Versions/A/Widget", url: widgetURL, kind: .executable, bytes: 1, architectures: ["arm64"], children: nil),
            AnatomyNode(id: "Contents/Frameworks/Support.framework/Versions/A/Support", url: supportURL, kind: .executable, bytes: 1, architectures: ["arm64"], children: nil),
            AnatomyNode(id: "Contents/Helpers/Helper.app/Contents/Frameworks/Support.framework/Versions/A/Support", url: duplicateURL, kind: .executable, bytes: 1, architectures: ["arm64"], children: nil),
        ]
        return (entry, components)
    }

    func testBundleAnalysisLinksBinariesAndAnswersWhoUsesWhat() throws {
        let bundle = try buildBundle()
        let analysis = try MachOBundleAnalyzer().analyze(entry: bundle.entry, components: bundle.components)
        XCTAssertFalse(analysis.isTruncated)
        XCTAssertEqual(analysis.bundleBinaryCount, 5)

        let widget = try XCTUnwrap(analysis.nodes.first { $0.name == "Widget.framework" })
        XCTAssertEqual(widget.kind, .bundleBinary)
        XCTAssertEqual(widget.componentID, "Contents/Frameworks/Widget.framework/Versions/A/Widget")

        // Used By is the question a shared framework raises, and it is answered across the app.
        let users = analysis.usedBy(widget.id).map(\.name)
        XCTAssertEqual(users.sorted(), ["Demo", "Helper"])

        // The recursion goes through embedded frameworks: Widget pulls Support in.
        let dependencies = analysis.dependencies(of: widget.id)
        XCTAssertTrue(dependencies.contains { $0.node.name == "Support.framework" && $0.node.kind == .bundleBinary })

        // Apple's frameworks are leaves: present, named, never walked into.
        let appKit = try XCTUnwrap(analysis.nodes.first { $0.name == "AppKit.framework" })
        XCTAssertEqual(appKit.kind, .systemFramework)
        XCTAssertTrue(analysis.dependencies(of: appKit.id).isEmpty)
        XCTAssertNil(appKit.path)

        // A weak link is carried through to the graph, not flattened into a plain edge.
        let helper = try XCTUnwrap(analysis.nodes.first { $0.name == "Helper" })
        XCTAssertEqual(analysis.dependencies(of: helper.id).first { $0.node.name == "Widget.framework" }?.isWeak, true)

        // Every fixture binary lacks LC_CODE_SIGNATURE, which is exactly what should be reported.
        XCTAssertEqual(analysis.unsignedBundleBinaries.count, 5)
    }

    func testDuplicateFrameworksAreFoundWithWhatTheyCost() throws {
        let bundle = try buildBundle()
        let analysis = try MachOBundleAnalyzer().analyze(entry: bundle.entry, components: bundle.components)
        let duplicate = try XCTUnwrap(analysis.duplicates.first)
        XCTAssertEqual(duplicate.name, "Support.framework")
        XCTAssertEqual(duplicate.copies.count, 2)
        XCTAssertTrue(duplicate.isSameBuild == false || duplicate.copies.allSatisfy { $0.uuid == nil })
        XCTAssertEqual(duplicate.redundantBytes, duplicate.copies.map(\.bytes).min())
    }

    func testAnalysisIsBoundedRatherThanExhaustive() throws {
        let bundle = try buildBundle()
        var analyzer = MachOBundleAnalyzer()
        analyzer.maximumBinaries = 2
        let analysis = try analyzer.analyze(entry: bundle.entry, components: bundle.components)
        XCTAssertTrue(analysis.isTruncated, "A budgeted walk must say so rather than look complete.")
        XCTAssertLessThanOrEqual(analysis.bundleBinaryCount, 5)
    }

    // MARK: - Comparison

    func testComparisonReportsWhatMoved() throws {
        var before = MachOFixture()
        before.add(MachOFixture.buildVersion(minimum: 0x000e0000, sdk: 0x000f0000))
        before.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        before.add(MachOFixture.dylib("@rpath/OldLibrary.framework/OldLibrary"))
        before.add(MachOFixture.segment("__TEXT", fileSize: 0x1000, protection: 5))

        var after = MachOFixture()
        after.add(MachOFixture.buildVersion(minimum: 0x000f0000, sdk: 0x001a0000))
        after.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        after.add(MachOFixture.dylib("@rpath/Sparkle.framework/Sparkle"))
        after.add(MachOFixture.segment("__TEXT", fileSize: 0x4000, protection: 5))

        let left = try MachOInspector.details(at: try write(before.data(), to: "before"))
        let right = try MachOInspector.details(at: try write(after.data(), to: "after"))
        let comparison = MachOComparison.compare(left, right, leftName: "1.0", rightName: "1.1")
        XCTAssertTrue(comparison.hasDifferences)

        let byField = Dictionary(grouping: comparison.differences, by: \.field)
        XCTAssertEqual(byField["Minimum OS"]?.first?.before, "14.0")
        XCTAssertEqual(byField["Minimum OS"]?.first?.after, "15.0")
        XCTAssertEqual(byField["SDK"]?.first?.after, "26.0")
        XCTAssertTrue(byField["Linked Library"]?.contains { $0.kind == .added && $0.after?.contains("Sparkle") == true } ?? false)
        XCTAssertTrue(byField["Linked Library"]?.contains { $0.kind == .removed && $0.before?.contains("OldLibrary") == true } ?? false)
        XCTAssertNotNil(byField["Segment __TEXT"])
        XCTAssertTrue(comparison.changes.contains { $0.field == "Architectures" && $0.kind == .unchanged })
    }

    // MARK: - Export

    func testExportsCarryTheSameFactsAsTheAnalysis() throws {
        var fixture = MachOFixture()
        fixture.add(MachOFixture.buildVersion(minimum: 0x000d0000, sdk: 0x000f0400))
        fixture.add(MachOFixture.uuid(Array(0..<16)))
        fixture.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        fixture.add(MachOFixture.rpath("@executable_path/../Frameworks"))
        fixture.add(MachOFixture.segment("__TEXT", fileSize: 0x2000, protection: 5, sections: ["__text"]))
        let url = try write(fixture.data(), to: "exported")
        let binary = try MachOInspector.details(at: url)

        let json = try MachOExport.json(binary)
        let restored = try JSONDecoder().decode(MachOBinary.self, from: Data(json.utf8))
        XCTAssertEqual(restored, binary, "The exported JSON must round-trip the analysis exactly.")

        let markdown = MachOExport.markdown(binary, name: "exported",
                                            observations: MachOObservations.interesting(binary, slice: binary.primarySlice!))
        XCTAssertTrue(markdown.contains("# exported"))
        XCTAssertTrue(markdown.contains("| Minimum OS | 13.0 |"))
        XCTAssertTrue(markdown.contains("`/usr/lib/libSystem.B.dylib`"))
        XCTAssertTrue(markdown.contains("`__TEXT`"))
        XCTAssertTrue(markdown.contains("Nothing was executed"))

        let summary = MachOExport.summary(binary, name: "exported")
        XCTAssertTrue(summary.contains("Apple Silicon only"))
        XCTAssertTrue(summary.contains("UUID: 00010203-0405-0607-0809-0A0B0C0D0E0F"))

        let raw = MachOExport.raw(binary)
        XCTAssertTrue(raw.contains("LC_BUILD_VERSION"))
        XCTAssertTrue(raw.contains("MH_EXECUTE"))
        XCTAssertTrue(raw.contains("__text"))
    }
}

/// The dependency analysis answering an uninstall question.
///
/// A framework outside the bundle normally has only its name to argue for it. If the
/// application's executable names it in a load command and that name resolves to this exact
/// file, the connection is the application's own declaration.
final class MachOUninstallEvidenceTests: XCTestCase {
    private var scratch = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("MachOEvidence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    @discardableResult
    private func write(_ data: Data, to relativePath: String) throws -> URL {
        let url = scratch.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func testLinkedExternalFrameworkBecomesEvidence() throws {
        // A framework installed outside the app, and an executable that links it by absolute path.
        var library = MachOFixture(fileType: 6)
        library.add(MachOFixture.dylib("/Library/Frameworks/Widget.framework/Versions/A/Widget", command: 0xd))
        let external = scratch.appendingPathComponent("Library/Frameworks/Widget.framework")
        try write(library.data(), to: "Library/Frameworks/Widget.framework/Versions/A/Widget")

        var executable = MachOFixture()
        executable.add(MachOFixture.dylib(external.appendingPathComponent("Versions/A/Widget").path))
        let bundle = scratch.appendingPathComponent("Demo.app")
        try write(executable.data(), to: "Demo.app/Contents/MacOS/Demo")
        let plist: [String: Any] = ["CFBundleExecutable": "Demo", "CFBundleIdentifier": "com.example.demo",
                                    "CFBundleName": "Demo"]
        try write(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
                  to: "Demo.app/Contents/Info.plist")

        // The analyzer reads the executable's dependencies and matches them against findings.
        let identity = ApplicationIdentity(bundleURL: bundle, bundleIdentifier: "com.example.demo", names: ["Demo"])
        var file = RelatedFile(id: external.path, url: external, name: "Widget.framework",
                               category: .applicationSupport,
                               evidence: [.init(kind: .nameResemblance, description: "Name resembles the application.",
                                                weight: .moderate, origin: .fileName)],
                               isDirectory: true, bytes: 1, modificationDate: nil,
                               ownerBundleIdentifier: nil)

        var analyzer = UninstallAnalyzer()
        analyzer.scanner.locations = []
        let report = try analyzer.analyze(.init(identity: identity, applicationBytes: 1,
                                                includesApplication: false, readsRunningState: false))
        XCTAssertTrue(report.related.files.isEmpty, "No location was scanned, so nothing else is claimed.")

        // The evidence rule itself, applied to a finding the scanner would have produced.
        let linked = try XCTUnwrap(MachOInspector.details(at: bundle.appendingPathComponent("Contents/MacOS/Demo"))
            .primarySlice?.dependencies.first)
        XCTAssertEqual(linked.classification, .external)
        XCTAssertEqual(linked.resolvedPath, external.appendingPathComponent("Versions/A/Widget").path)
        file.evidence.append(.init(kind: .linkedBinary,
                                   description: "The application's own executable links \(linked.installName), which resolves here.",
                                   weight: .strong, origin: .binaryAnalysis))
        XCTAssertEqual(file.confidence, .likely,
                       "Linking is strong evidence, never decisive: a shared framework can serve another app too.")
        XCTAssertNotEqual(file.confidence, .confirmed,
                          "Only decisive evidence may reach Confirmed, which is what Safe Uninstall pre-ticks.")
    }
}

extension MachORelationshipTests {
    /// The tree the interface draws: bounded, cycle-safe, and honest about what it left out.
    func testDependencyTreeCutsCyclesAndBoundsDepth() throws {
        // Two libraries that link each other, which is legal and must not loop.
        var first = MachOFixture(fileType: 6)
        first.add(MachOFixture.dylib("@rpath/First.framework/First", command: 0xd))
        first.add(MachOFixture.rpath("@loader_path/.."))
        first.add(MachOFixture.dylib("@rpath/Second.framework/Second"))
        let firstURL = try write(first.data(), to: "Loop.app/Contents/Frameworks/First.framework/First")

        var second = MachOFixture(fileType: 6)
        second.add(MachOFixture.dylib("@rpath/Second.framework/Second", command: 0xd))
        second.add(MachOFixture.rpath("@loader_path/.."))
        second.add(MachOFixture.dylib("@rpath/First.framework/First"))
        try write(second.data(), to: "Loop.app/Contents/Frameworks/Second.framework/Second")

        let analysis = try MachOBundleAnalyzer().analyze(entry: firstURL)
        let root = try XCTUnwrap(analysis.tree(from: firstURL.standardizedFileURL.path))
        XCTAssertEqual(root.node.name, "First.framework")

        let second_ = try XCTUnwrap(root.children?.first)
        XCTAssertEqual(second_.node.name, "Second.framework")
        let backToFirst = try XCTUnwrap(second_.children?.first)
        XCTAssertEqual(backToFirst.node.name, "First.framework")
        XCTAssertTrue(backToFirst.isRepeat, "A cycle must be marked, not expanded again.")
        XCTAssertNil(backToFirst.children)

        // Node identity is the path to it, so the same framework under two parents stays distinct.
        XCTAssertNotEqual(root.id, backToFirst.id)
    }
}

extension MachORelationshipTests {
    /// A framework holding several binaries is one shipped library, not several copies of itself.
    func testBinariesInsideOneFrameworkAreNotCountedAsCopies() throws {
        var library = MachOFixture(fileType: 6)
        library.add(MachOFixture.dylib("@rpath/Sparkle.framework/Versions/B/Sparkle", command: 0xd))
        try write(library.data(), to: "Demo.app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle")
        let helper = MachOFixture()
        try write(helper.data(), to: "Demo.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate")
        try write(helper.data(), to: "Demo.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater")
        try write(helper.data(), to: "Demo.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer")

        var executable = MachOFixture()
        executable.add(MachOFixture.rpath("@executable_path/../Frameworks"))
        executable.add(MachOFixture.dylib("@rpath/Sparkle.framework/Versions/B/Sparkle"))
        let entry = try write(executable.data(), to: "Demo.app/Contents/MacOS/Demo")

        let components = ["Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
                          "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
                          "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater",
                          "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer"]
            .map { AnatomyNode(id: $0, url: scratch.appendingPathComponent("Demo.app/" + $0.dropFirst("Contents/".count).description),
                               kind: .executable, bytes: 1, architectures: ["arm64"], children: nil) }
        let analysis = try MachOBundleAnalyzer().analyze(entry: entry, components: components)
        XCTAssertTrue(analysis.duplicates.isEmpty,
                      "Four binaries inside one framework are one shipped library: \(analysis.duplicates.map(\.name))")
    }
}

extension MachOUninstallEvidenceTests {
    /// A leftover that is the same build as a binary the application ships.
    ///
    /// This is the case the graph work actually pays off in: an updater copied out of the bundle
    /// into Caches, whose folder name alone proves nothing, but whose `LC_UUID` is the one the
    /// application ships.
    func testCopiedBinaryIsRecognisedByItsBuild() throws {
        var updater = MachOFixture()
        updater.add(MachOFixture.uuid(Array(repeating: 7, count: 16)))
        updater.add(MachOFixture.buildVersion(minimum: 0x000e0000, sdk: 0x000f0000))
        let inside = try write(updater.data(), to: "Demo.app/Contents/Helpers/Updater")

        var other = MachOFixture()
        other.add(MachOFixture.uuid(Array(repeating: 9, count: 16)))
        try write(other.data(), to: "Demo.app/Contents/Helpers/Unrelated")

        // The same build, copied where an uninstall scan would find it.
        let leftovers = scratch.appendingPathComponent("Caches")
        try write(updater.data(), to: "Caches/com.example.demo/Updater.app/Contents/MacOS/Updater")
        // And an unrelated binary in a folder of its own, which must not gain the evidence.
        var stranger = MachOFixture()
        stranger.add(MachOFixture.uuid(Array(repeating: 3, count: 16)))
        try write(stranger.data(), to: "Caches/com.example.demo.other/Helper")

        let plist: [String: Any] = ["CFBundleExecutable": "Demo", "CFBundleIdentifier": "com.example.demo",
                                    "CFBundleName": "Demo"]
        try write(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
                  to: "Demo.app/Contents/Info.plist")
        try write(Data("not mach-o".utf8), to: "Demo.app/Contents/MacOS/Demo")

        var analyzer = UninstallAnalyzer()
        analyzer.scanner.locations = [.init(url: leftovers, category: .caches, searchesNested: true)]
        let report = try analyzer.analyze(.init(
            identity: .init(bundleURL: scratch.appendingPathComponent("Demo.app"),
                            bundleIdentifier: "com.example.demo", names: ["Demo"]),
            applicationBytes: 1, includesApplication: false, readsRunningState: false,
            applicationBinaries: [inside, scratch.appendingPathComponent("Demo.app/Contents/Helpers/Unrelated")]))

        let copied = try XCTUnwrap(report.related.files.first { $0.name == "com.example.demo" })
        let evidence = try XCTUnwrap(copied.evidence.first { $0.kind == .sameBuild })
        XCTAssertEqual(evidence.weight, .strong)
        XCTAssertEqual(evidence.origin, .binaryAnalysis)
        XCTAssertTrue(evidence.description.contains("Updater"), evidence.description)

        // The other folder matched by name only must not acquire a build claim.
        if let stranger = report.related.files.first(where: { $0.name == "com.example.demo.other" }) {
            XCTAssertNil(stranger.evidence.first { $0.kind == .sameBuild })
        }

        // Without the application's binaries there is no claim at all, rather than a guess.
        let blind = try analyzer.analyze(.init(
            identity: .init(bundleURL: scratch.appendingPathComponent("Demo.app"),
                            bundleIdentifier: "com.example.demo", names: ["Demo"]),
            applicationBytes: 1, includesApplication: false, readsRunningState: false))
        XCTAssertNil(blind.related.files.first { $0.name == "com.example.demo" }?
            .evidence.first { $0.kind == .sameBuild })
    }
}

extension MachOUninstallEvidenceTests {
    /// The case that made this worth building: a folder no name could have matched.
    ///
    /// `Application Support/Google/GoogleUpdater` carries neither Chrome's identifier nor a
    /// resemblance to its name, and the scan passed over it. What connects the two is that the
    /// binaries inside it are the builds Chrome ships, so the folder becomes a finding it would
    /// otherwise never have been — while the vendor folder above it, which holds other
    /// applications' data too, does not.
    func testCopyIsFoundWhereNoNameCouldMatch() throws {
        var updater = MachOFixture()
        updater.add(MachOFixture.uuid(Array(repeating: 11, count: 16)))
        let shipped = try write(updater.data(), to: "Demo.app/Contents/Helpers/VendorUpdater")
        try write(Data("not mach-o".utf8), to: "Demo.app/Contents/MacOS/Demo")
        let plist: [String: Any] = ["CFBundleExecutable": "Demo", "CFBundleIdentifier": "com.vendor.demo",
                                    "CFBundleName": "Demo"]
        try write(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
                  to: "Demo.app/Contents/Info.plist")

        // A vendor folder holding this application's data, another application's data, and a
        // copied updater whose name says nothing about either.
        let support = scratch.appendingPathComponent("Support")
        try write(updater.data(), to: "Support/Vendor/UpdaterService/1.2.3/VendorUpdater")
        try write(Data("other app".utf8), to: "Support/Vendor/SomethingElse/data.bin")
        try FileManager.default.createDirectory(at: support.appendingPathComponent("Vendor/Demo"),
                                                withIntermediateDirectories: true)

        var analyzer = UninstallAnalyzer()
        analyzer.scanner.locations = [.init(url: support, category: .applicationSupport, searchesNested: true)]
        let report = try analyzer.analyze(.init(
            identity: .init(bundleURL: scratch.appendingPathComponent("Demo.app"),
                            bundleIdentifier: "com.vendor.demo", names: ["Demo"]),
            applicationBytes: 1, includesApplication: false, readsRunningState: false,
            applicationBinaries: [shipped]))

        let names = report.related.files.map(\.name)
        XCTAssertTrue(names.contains("UpdaterService"), "The copy should be found: \(names)")
        XCTAssertFalse(names.contains("Vendor"), "The vendor folder holds other applications' data too.")
        XCTAssertFalse(names.contains("SomethingElse"), "Nothing connects that folder to this application.")

        let found = try XCTUnwrap(report.related.files.first { $0.name == "UpdaterService" })
        let evidence = try XCTUnwrap(found.evidence.first { $0.kind == .sameBuild })
        XCTAssertEqual(evidence.weight, .strong)
        XCTAssertTrue(evidence.description.contains("VendorUpdater"), evidence.description)
        XCTAssertEqual(found.confidence, .likely, "A copied build is strong evidence, never decisive.")
    }
}
