import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class LaunchdDeclarationTests: XCTestCase {
    func testOnlyEffectiveExecutableIsInterpreted() throws {
        let arguments = ["/Applications/Other.app/Contents/MacOS/Other", "/Applications/Notes.app/Contents/MacOS/Notes"]
        let job = try XCTUnwrap(LaunchdDeclaration(["Label": "com.example.job",
            "Program": "/usr/bin/true", "ProgramArguments": arguments, "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false], "Disabled": false]))
        XCTAssertEqual(job.absoluteProgram, "/usr/bin/true")
        XCTAssertEqual(job.runAtLoad, true)
        XCTAssertEqual(job.disabled, false)
        XCTAssertTrue(job.keepAliveConfigured)
        XCTAssertEqual(LaunchdDeclaration(["Label":"job","ProgramArguments":arguments])?.absoluteProgram, arguments[0])
        XCTAssertNil(LaunchdDeclaration(["Label":"job","Program":"/tmp/../usr/bin/true","ProgramArguments":arguments])?.absoluteProgram)
        XCTAssertEqual(LaunchdDeclaration(["Label":"job","BundleProgram":"Contents/MacOS/Worker"])?.target, .bundleRelative("Contents/MacOS/Worker"))
        XCTAssertEqual(LaunchdDeclaration(["Label":"job","BundleProgram":"../outside"])?.target, .unresolved)
        XCTAssertEqual(LaunchdDeclaration(["Label":"job","BundleProgram":"Contents/MacOS/Worker","Program":"/usr/bin/true"])?.target, .unresolved)
        XCTAssertNil(LaunchdDeclaration(["Label":"job\nspoof"]))
        XCTAssertNil(LaunchdDeclaration(["Label":"job","RunAtLoad":1])?.runAtLoad)
    }

    func testBundledDeclarationsRejectAliasesAndReportPartial() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        let agents = app.appendingPathComponent("Contents/Library/LaunchAgents")
        let daemons = app.appendingPathComponent("Contents/Library/LaunchDaemons")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: daemons, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["Label":"com.example.job","BundleProgram":"Contents/MacOS/Worker"], format: .binary, options: 0)
        try data.write(to: agents.appendingPathComponent("agent.plist"))
        try data.write(to: daemons.appendingPathComponent("daemon.plist"))
        try data.write(to: root.appendingPathComponent("outside.plist"))
        try FileManager.default.createSymbolicLink(at: agents.appendingPathComponent("alias.plist"), withDestinationURL: root.appendingPathComponent("outside.plist"))
        let scan = LaunchdDeclaration.bundled(in: app)
        XCTAssertTrue(scan.partial)
        XCTAssertEqual(scan.jobs.map(\.type), [.launchAgent, .launchDaemon])
        XCTAssertEqual(scan.jobs.map(\.declaration.label), ["com.example.job","com.example.job"])
        try FileManager.default.removeItem(at: daemons)
        try FileManager.default.createSymbolicLink(at: daemons, withDestinationURL: agents)
        let escaped = LaunchdDeclaration.bundled(in: app)
        XCTAssertTrue(escaped.partial)
        XCTAssertEqual(escaped.jobs.map(\.type), [.launchAgent])
    }

    func testGraphShowsShippedDeclarationsAndUnknownRuntime() async throws {
        let fixture = try AnatomyFixtureApplication()
        defer { fixture.remove() }
        try fixture.fixture.infoPlist(["Label":"com.example.agent", "BundleProgram":"Contents/MacOS/Fixture",
                                       "RunAtLoad":true], at:"Contents/Library/LaunchAgents/agent.plist")
        try fixture.fixture.infoPlist(["Label":"com.example.daemon", "Program":"/usr/bin/true"],
                                      at:"Contents/Library/LaunchDaemons/daemon.plist")
        let report = try AnatomyEngine().inspect(at: fixture.url)
        let bundle = await BundleAnalyzer().analyze(report: report, signature: nil)
        let facts = BundleAnatomyContributor(bundle).facts()
        let agent = try XCTUnwrap(facts.entities.first { $0.type == .launchAgent })
        let daemon = try XCTUnwrap(facts.entities.first { $0.type == .launchDaemon })
        XCTAssertEqual(agent.title, "com.example.agent")
        XCTAssertEqual(daemon.title, "com.example.daemon")
        for job in [agent,daemon] {
            XCTAssertEqual(job.attributes(named: "Runtime status").first?.value,
                           "Not checked — registration and running state are unknown")
            XCTAssertTrue(facts.relationships.contains { $0.target == job.id && $0.type == .contains })
        }
        XCTAssertTrue(facts.relationships.contains { $0.source == agent.id && $0.type == .executes })
        XCTAssertFalse(facts.relationships.contains { $0.source == daemon.id && $0.type == .executes })
    }

    func testGraphRetainsOnlyTheReportSnapshotAfterBundleReplacement() async throws {
        let fixture = try AnatomyFixtureApplication()
        defer { fixture.remove() }
        let relative = "Contents/Library/LaunchAgents/agent.plist"
        try fixture.fixture.infoPlist(["Label":"com.example.original",
            "BundleProgram":"Contents/MacOS/Fixture"], at:relative)
        let witness = try XCTUnwrap(LaunchdDeclaration.rootWitness(fixture.url))
        let report = try AnatomyEngine().inspect(at: fixture.url)
        let oldRoot = fixture.url.deletingLastPathComponent().appendingPathComponent("moved-original.app")
        try FileManager.default.moveItem(at: fixture.url, to: oldRoot)
        defer { try? FileManager.default.removeItem(at: oldRoot) }
        try fixture.fixture.infoPlist(["Label":"com.example.replacement"], at:relative)
        XCTAssertEqual(LaunchdDeclaration.bundled(in: fixture.url, expectedRoot: witness), .unavailable)
        let bundle = await BundleAnalyzer().analyze(report: report)
        XCTAssertEqual(bundle.launchd.jobs.map(\.declaration.label), ["com.example.original"])
        let facts = BundleAnatomyContributor(bundle).facts()
        XCTAssertEqual(facts.entities.filter { $0.type == .launchAgent }.map(\.title), ["com.example.original"])
        let detached = bundle.archivePresentation(memberPath: "Example.app")
        XCTAssertEqual(detached.launchd, bundle.launchd)
        XCTAssertEqual(report.archivePresentation(memberPath: "Example.app").launchd, report.launchd)
        XCTAssertEqual(try AnatomyEngine().inspect(at: fixture.url).launchd.jobs.map(\.declaration.label), ["com.example.replacement"])
    }

    func testInventoryRejectsDeclarationsThatWereAddedOrChangedAfterScan() throws {
        let fixture = try AnatomyFixtureApplication()
        defer { fixture.remove() }
        let folder = "Contents/Library/LaunchAgents"
        try fixture.fixture.infoPlist(["Label":"original"], at:folder + "/original.plist")
        let report = try AnatomyEngine().inspect(at: fixture.url)
        try fixture.fixture.infoPlist(["Label":"replacement-with-different-size"], at:folder + "/original.plist")
        try fixture.fixture.infoPlist(["Label":"new"], at:folder + "/new.plist")
        let result = LaunchdDeclaration.bundled(in: fixture.url, inventory: report.root)
        XCTAssertTrue(result.partial)
        XCTAssertTrue(result.jobs.isEmpty)
    }

    func testPhysicalWitnessRejectsSameLengthNameReplacement() throws {
        let fixture = try AnatomyFixtureApplication()
        defer { fixture.remove() }
        let relative = "Contents/Library/LaunchAgents/agent.plist"
        let url = fixture.url.appendingPathComponent(relative)
        try fixture.fixture.infoPlist(["Label":"original"], at:relative)
        let report = try AnatomyEngine().inspect(at: fixture.url)
        let witness = try XCTUnwrap(LaunchdDeclaration.fileWitness(url, relativePath: relative))
        let date = try XCTUnwrap(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let old = url.deletingLastPathComponent().appendingPathComponent("old")
        try FileManager.default.moveItem(at: url, to: old)
        try fixture.fixture.infoPlist(["Label":"replaced"], at:relative)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let result = LaunchdDeclaration.bundled(in: fixture.url, inventory: report.root,
                                               fileWitnesses: [relative: witness])
        XCTAssertTrue(result.partial)
        XCTAssertTrue(result.jobs.isEmpty)
    }

    func testExternalHelperGraphUsesOnlyExactInspectedDeclaredTarget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let agents = root.appendingPathComponent("LaunchAgents")
        let app = root.appendingPathComponent("Notes.app")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let helper = root.appendingPathComponent("Worker")
        try Data([0]).write(to: helper)
        func write(_ name: String,_ dict: [String:Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: agents.appendingPathComponent(name))
        }
        try write("primary.plist", ["Label":"com.example.Notes.worker","Program":helper.path])
        try write("decoy.plist", ["Label":"com.example.Notes.decoy","Program":"/usr/bin/true","ProgramArguments":[helper.path]])
        try write("relative.plist", ["Label":"com.example.Notes.relative","BundleProgram":"Worker"])
        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: agents, category: .launchAgent, parsesLaunchdJobs: true)]
        let result = try scanner.scan(.init(bundleURL:app,bundleIdentifier:"com.example.Notes",names:["Notes"],applicationGroups:[]))
        let report = UninstallReport(application:nil,related:result,running:.unknown,analyzedAt:Date())
        let facts = UninstallAnatomyContributor(report,applicationURL:app).facts()
        let edges = facts.relationships.filter { $0.type == .executes }
        XCTAssertEqual(edges.count, 1)
        let edge = try XCTUnwrap(edges.first)
        XCTAssertEqual(facts.entities.first { $0.id == edge.source }?.title,"primary.plist")
        XCTAssertEqual(facts.entities.first { $0.id == edge.target }?.title,"Worker")
        let helperFile = try XCTUnwrap(result.files.first { $0.name == "Worker" })
        XCTAssertNotEqual(helperFile.confidence, .confirmed)
        XCTAssertFalse(facts.relationships.contains { $0.target == edge.target && $0.type == .owns })
    }

    func testInstalledScannerDoesNotMistakeArgumentsForExecutableOrOwner() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let agents = root.appendingPathComponent("LaunchAgents")
        let bundle = root.appendingPathComponent("Notes.app")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let path = bundle.appendingPathComponent("Contents/MacOS/Notes").path
        let decoy = root.appendingPathComponent("unrelated-data")
        try Data().write(to: decoy)
        func write(_ name: String,_ dict: [String:Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: agents.appendingPathComponent(name))
        }
        try write("unrelated.plist", ["Label":"other.job","Program":"/usr/bin/true","ProgramArguments":[path]])
        try write("unrelated2.plist", ["Label":"another.job","ProgramArguments":["/usr/bin/true",path]])
        try write("argument-client.plist", ["Label":"other.client","ProgramArguments":["/usr/bin/true","identifier \"com.example.Notes\""],"EnvironmentVariables":["fake":"identifier \"com.example.Notes\""]])
        try write("missing-program.plist", ["Label":"other.missing","Program":path])
        try write("prefix-client.plist", ["Label":"other.prefix","SMAuthorizedClients":["identifier com.example.NotesEvil"]])
        try write("com.example.Notes.decoy.plist", ["Label":"unrelated.job","Program":"/usr/bin/true"])
        try write("com.example.Notes.agent.plist", ["Label":"com.example.Notes.agent","ProgramArguments":["/usr/bin/true",decoy.path]])
        var scanner = RelatedFileScanner()
        scanner.locations = [.init(url: agents, category: .launchAgent, parsesLaunchdJobs: true)]
        let result = try scanner.scan(.init(bundleURL:bundle,bundleIdentifier:"com.example.Notes",names:["Notes"],applicationGroups:[]))
        XCTAssertEqual(result.files.map(\.name), ["com.example.Notes.agent.plist"])
        XCTAssertEqual(result.files.first?.launchDeclaration?.absoluteProgram,"/usr/bin/true")
        XCTAssertFalse(result.files.first?.evidence.contains { $0.kind == .launchdRunsApplication } ?? true)
    }
}
