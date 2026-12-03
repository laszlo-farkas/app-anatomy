import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// What the anatomy graph says about the files an application's processes hold open.
///
/// The graph is a projection of the runtime domain, and most of these tests are about what it
/// must refuse to say: that opening a file is owning it, that a descriptor opened for writing is
/// a write, or that two files sharing a name are one file.
final class OpenFileGraphTests: XCTestCase {
    private let application = URL(fileURLWithPath: "/Applications/Fixture.app")
    private static let home = FileManager.default.homeDirectoryForCurrentUser.canonicalPath

    // MARK: Fixtures

    private func identity(_ pid: pid_t, started: TimeInterval = 1_000) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: started))
    }

    private func process(_ pid: pid_t, name: String, component: String = "Contents/MacOS/Fixture",
                         started: TimeInterval = 1_000) -> RunningProcess {
        RunningProcess(
            identity: identity(pid, started: started), parentID: 1, name: name,
            executableURL: URL(fileURLWithPath: "/Applications/Fixture.app/\(component)"),
            component: component, classification: .main,
            ownership: .embedded(component: component, bundleName: "Fixture.app",
                                 classification: .main))
    }

    private func descriptor(pid: pid_t, fd: Int32, path: String, device: UInt32 = 1,
                            inode: UInt64 = 100, kind: VnodeKind = .regularFile,
                            flags: UInt32 = 0x1, links: UInt16 = 1,
                            started: TimeInterval = 1_000) -> OpenFileDescriptor {
        OpenFileDescriptor(
            process: identity(pid, started: started), descriptor: fd, path: path,
            isPathComplete: true, kind: kind,
            object: FileObjectIdentity(deviceID: device, inode: inode), linkCount: links,
            sizeBytes: kind == .regularFile ? 2_048 : nil,
            access: OpenFileInspector.accessMode(flags), observedAt: Date())
    }

    private func reading(_ descriptors: [OpenFileDescriptor], of process: RunningProcess,
                         sockets: Int = 0) -> ProcessFileReading {
        ProcessFileReading(
            process: process.identity, processName: process.name, component: process.component,
            descriptors: .known(descriptors, .observed("Read for the test.", by: .openFiles)),
            listedDescriptorCount: descriptors.count + sockets, socketDescriptorCount: sockets,
            observedAt: Date())
    }

    private func absentReading(_ absence: Absence, of process: RunningProcess,
                               volatile: Int = 0) -> ProcessFileReading {
        ProcessFileReading(
            process: process.identity, processName: process.name, component: process.component,
            descriptors: .absent(absence), listedDescriptorCount: volatile,
            volatileDescriptorCount: volatile, observedAt: Date())
    }

    /// Builds the anatomy from a process population and the readings taken of it.
    private func assemble(processes: [RunningProcess],
                          readings: [ProcessFileReading]) -> ApplicationAnatomy {
        var inputs = ApplicationAnatomyEngine.Inputs()
        inputs.processes = ProcessSnapshot(processes: processes, capturedAt: Date())
        inputs.openFiles = OpenFileSnapshot(applicationURL: application, readings: readings,
                                            startedAt: Date(), completedAt: Date())
        return ApplicationAnatomyEngine(url: application).assemble(inputs)
    }

    private func fileNodes(_ anatomy: ApplicationAnatomy) -> [AnatomyEntity] {
        anatomy.entities(ofType: .file)
    }

    private func opens(_ anatomy: ApplicationAnatomy) -> [AnatomyRelationship] {
        anatomy.relationships.filter { $0.type == .opens }
    }

    // MARK: Process attribution

    func testTheProcessThatHeldTheDescriptorIsTheOneThatGetsTheEdge() throws {
        let main = process(101, name: "Fixture")
        let helper = process(102, name: "Fixture Helper", component: "Contents/MacOS/Helper")
        let anatomy = assemble(processes: [main, helper], readings: [
            reading([], of: main),
            reading([descriptor(pid: 102, fd: 7, path: "/tmp/foo.db")], of: helper),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        let edges = anatomy.incoming(to: file.id).filter { $0.type == .opens }
        XCTAssertEqual(edges.count, 1)
        let holder = try XCTUnwrap(anatomy.entity(edges[0].source))
        XCTAssertEqual(holder.title, "Fixture Helper")
    }

    /// Three helpers under one name are three processes. Attribution by name would give all
    /// three an edge, or give it to whichever was found first.
    func testProcessesSharingANameDoNotCollide() throws {
        let helpers = (101...103).map { process(pid_t($0), name: "Electron Helper",
                                                component: "Contents/MacOS/Helper") }
        let anatomy = assemble(processes: helpers, readings: [
            reading([], of: helpers[0]),
            reading([descriptor(pid: 102, fd: 9, path: "/tmp/foo.db")], of: helpers[1]),
            reading([], of: helpers[2]),
        ])
        XCTAssertEqual(anatomy.entities(ofType: .process).count, 3)
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        let edges = anatomy.incoming(to: file.id).filter { $0.type == .opens }
        XCTAssertEqual(edges.count, 1, "Only the process that held the descriptor opened the file.")
        let holder = try XCTUnwrap(anatomy.entity(edges[0].source))
        XCTAssertEqual(holder.identity.processIdentity?.pid, 102)
    }

    func testEveryProcessOfTheApplicationCanHoldItsOwnFiles() throws {
        let main = process(101, name: "Fixture")
        let helper = process(102, name: "Fixture Helper", component: "Contents/MacOS/Helper")
        let anatomy = assemble(processes: [main, helper], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/a.db", inode: 1)], of: main),
            reading([descriptor(pid: 102, fd: 3, path: "/tmp/b.db", inode: 2)], of: helper),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 2)
        XCTAssertEqual(opens(anatomy).count, 2)
    }

    // MARK: File object identity

    func testTwoDescriptorsOfOneProcessOnOneObjectAreOneEdgeWithTwoObservations() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([
                descriptor(pid: 101, fd: 12, path: "/tmp/database.sqlite", inode: 500),
                descriptor(pid: 101, fd: 18, path: "/tmp/database.sqlite", inode: 500),
            ], of: main),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 1)
        let edges = opens(anatomy)
        XCTAssertEqual(edges.count, 1, "One process opening one object is one relationship.")
        XCTAssertEqual(edges[0].evidence.count, 2,
                       "Both descriptors remain as observations behind it.")
        XCTAssertTrue(edges[0].evidence.contains { $0.detail.contains("descriptor 12") })
        XCTAssertTrue(edges[0].evidence.contains { $0.detail.contains("descriptor 18") })
    }

    func testTwoProcessesOnOneObjectAreOneNodeAndTwoEdges() throws {
        let main = process(101, name: "Fixture")
        let helper = process(102, name: "Fixture Helper", component: "Contents/MacOS/Helper")
        let shared = "/tmp/shared.db"
        let anatomy = assemble(processes: [main, helper], readings: [
            reading([descriptor(pid: 101, fd: 3, path: shared, inode: 700)], of: main),
            reading([descriptor(pid: 102, fd: 4, path: shared, inode: 700)], of: helper),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 1)
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(anatomy.incoming(to: file.id).filter { $0.type == .opens }.count, 2)
    }

    /// One object reached through two names is one object.
    func testOneObjectObservedAtTwoPathsIsOneNode() throws {
        let main = process(101, name: "Fixture")
        let helper = process(102, name: "Fixture Helper", component: "Contents/MacOS/Helper")
        let anatomy = assemble(processes: [main, helper], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "\(Self.home)/Documents/notes.db", inode: 900)],
                    of: main),
            reading([descriptor(pid: 102, fd: 4,
                                path: "\(Self.home)/Library/Application Support/Fixture/notes.db",
                                inode: 900)], of: helper),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 1, "Same device and inode: one file.")
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        // Both names survive on the node, each with where it is.
        XCTAssertEqual(file.attribute("Path 1"), "\(Self.home)/Documents/notes.db")
        XCTAssertEqual(file.attribute("Standard Location 1"), "User File")
        XCTAssertEqual(file.attribute("Path 2"),
                       "\(Self.home)/Library/Application Support/Fixture/notes.db")
        XCTAssertEqual(file.attribute("Standard Location 2"), "Application Support")
    }

    /// The regression that path identity would get wrong: a file replaced while the inspection
    /// runs is two objects reported at one name.
    func testTwoObjectsReportedAtOnePathStayTwoNodes() throws {
        let main = process(101, name: "Fixture")
        let helper = process(102, name: "Fixture Helper", component: "Contents/MacOS/Helper")
        let anatomy = assemble(processes: [main, helper], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/foo.db", device: 1, inode: 100)], of: main),
            reading([descriptor(pid: 102, fd: 3, path: "/tmp/foo.db", device: 1, inode: 200)], of: helper),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 2,
                       "Same name, different inode: two files, and the path must not merge them.")
        XCTAssertEqual(opens(anatomy).count, 2)
    }

    func testOneInodeOnTwoDevicesStaysTwoNodes() {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([
                descriptor(pid: 101, fd: 3, path: "/Volumes/A/x", device: 1, inode: 42),
                descriptor(pid: 101, fd: 4, path: "/Volumes/B/x", device: 2, inode: 42),
            ], of: main),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 2)
    }

    func testTheRuntimeFileNodeIsIdentifiedByObjectRatherThanPath() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/x.db", device: 7, inode: 55)], of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(file.identity.filesystemObject, FileObjectIdentity(deviceID: 7, inode: 55))
        XCTAssertNil(file.identity.canonicalPath,
                     "A path identity here would merge two different files reported at one name.")
        XCTAssertEqual(file.attribute("Filesystem Object"), "7:55")
    }

    // MARK: What the graph must not say

    func testAUserDocumentProducesAnOpensEdgeAndNothingElse() throws {
        let main = process(101, name: "Fixture")
        let contract = "\(Self.home)/Documents/customer-contract.pdf"
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 5, path: contract, inode: 300)], of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(file.attribute("Standard Location"), "User File")

        let touching = anatomy.relationships(touching: file.id)
        XCTAssertEqual(Set(touching.map(\.type)), [.opens],
                       "Opening somebody's document creates one observation and no claim on it.")
        for forbidden in [AnatomyRelationshipType.owns, .contains, .installs, .declares, .embeds] {
            XCTAssertFalse(anatomy.relationships.contains { $0.type == forbidden && $0.target == file.id },
                           "\(forbidden) must never be created from an open descriptor.")
        }
    }

    func testAnApplicationSupportFileOfAnotherVendorProducesOpensOnly() throws {
        let main = process(101, name: "Fixture")
        let shared = "\(Self.home)/Library/Application Support/OtherVendor/shared.db"
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 5, path: shared, inode: 301)], of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(file.attribute("Standard Location"), "Application Support")
        XCTAssertEqual(Set(anatomy.relationships(touching: file.id).map(\.type)), [.opens])
    }

    func testAGroupContainerFileProducesNoExclusiveOwnership() throws {
        let main = process(101, name: "Fixture")
        let shared = "\(Self.home)/Library/Group Containers/ABC.com.example/shared.db"
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 5, path: shared, inode: 302)], of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(file.attribute("Standard Location"), "Group Container")
        XCTAssertEqual(Set(anatomy.relationships(touching: file.id).map(\.type)), [.opens])
    }

    /// A process holding a file inside its own bundle is an observation about the process. That
    /// the application contains the file is the bundle inspector's to prove.
    func testAFileInsideTheBundleDoesNotBecomeAContainsEdge() throws {
        let main = process(101, name: "Fixture")
        let resource = "/Applications/Fixture.app/Contents/Resources/config.json"
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 5, path: resource, inode: 303)], of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(file.attribute("Standard Location"), "Application Bundle")
        XCTAssertEqual(Set(anatomy.relationships(touching: file.id).map(\.type)), [.opens])
    }

    // MARK: Access mode is not activity

    /// The vocabulary itself, not just what the contributor happens to emit.
    ///
    /// These used to read `contains { $0.type == .reads }`, which could only ever prove that
    /// today's contributor does not produce the edge. The cases existed, so tomorrow's could.
    /// Asserting on the raw values instead fails the moment anybody puts them back, which is
    /// the actual guarantee: App Anatomy observes attachments and has nothing that establishes
    /// activity, so it must not own words for activity.
    func testTheRelationshipVocabularyHasNoWordForActivity() {
        let activity = ["Reads", "Writes", "Read", "Wrote", "Modified", "Accessed"]
        for word in activity {
            XCTAssertNil(AnatomyRelationshipType(rawValue: word),
                         "\(word) claims activity. Nothing this product reads can establish it.")
        }
    }

    func testADescriptorOpenedForReadingProducesOnlyAnOpensEdge() {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/r.db", flags: 0x1)], of: main),
        ])
        XCTAssertEqual(Set(opens(anatomy).map(\.type)), [.opens])
    }

    func testADescriptorOpenedForWritingProducesOnlyAnOpensEdge() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/w.db", flags: 0x2)], of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(Set(anatomy.relationships(touching: file.id).map(\.type)), [.opens],
                       "Opened for writing is not observed writing.")
        let edge = try XCTUnwrap(opens(anatomy).first)
        XCTAssertTrue(edge.evidence[0].detail.contains("Descriptor access: write"),
                      "The access mode is context on the observation.")
        XCTAssertTrue(edge.evidence[0].detail.contains("not evidence that anything was read or written"))
    }

    func testAReadWriteDescriptorProducesOnlyAnOpensEdge() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/rw.db", flags: 0x3)], of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(Set(anatomy.relationships(touching: file.id).map(\.type)), [.opens])
        XCTAssertEqual(opens(anatomy).count, 1)
    }

    // MARK: Nothing observed, nothing invented

    func testARestrictedReadingCreatesNoFileNodeOrEdge() {
        let main = process(101, name: "Fixture")
        let helper = process(102, name: "Fixture Helper", component: "Contents/MacOS/Helper")
        let anatomy = assemble(processes: [main, helper], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/a.db")], of: main),
            absentReading(.accessRestricted(because: "A test refusal."), of: helper),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 1)
        XCTAssertEqual(opens(anatomy).count, 1, "An absence is not an edge to an unknown file.")
        XCTAssertEqual(anatomy.entities(ofType: .process).count, 2,
                       "The refused process is still a process, and still in the graph.")
    }

    func testVolatileDescriptorsCreateNoSyntheticFileNode() {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            absentReading(.unknown(because: "They all closed mid-read."), of: main, volatile: 4),
        ])
        XCTAssertTrue(fileNodes(anatomy).isEmpty,
                      "Four descriptors went away. There is nothing to name and nothing is named.")
        XCTAssertTrue(opens(anatomy).isEmpty)
    }

    func testSocketDescriptorsDoNotBecomeFileNodes() {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main],
                               readings: [reading([], of: main, sockets: 12)])
        XCTAssertTrue(fileNodes(anatomy).isEmpty,
                      "Twelve sockets are the network inspector's, and they are not files.")
    }

    // MARK: Nothing observed is discarded

    /// The include filter is gone. A system library a process holds open is a real observation,
    /// and hiding it is the interface's decision to make later, not the graph's to make now.
    func testSystemAndTemporaryFilesAreContributedRatherThanFilteredOut() {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([
                descriptor(pid: 101, fd: 3, path: "/usr/lib/libSystem.B.dylib", inode: 1),
                descriptor(pid: 101, fd: 4, path: "/System/Library/CoreServices/x", inode: 2),
                descriptor(pid: 101, fd: 5, path: "/private/tmp/scratch", inode: 3),
                descriptor(pid: 101, fd: 6, path: "/dev/null", inode: 4, kind: .characterDevice),
                descriptor(pid: 101, fd: 7, path: "/Volumes/Backup/x", inode: 5),
            ], of: main),
        ])
        XCTAssertEqual(fileNodes(anatomy).count, 5)
        let locations = Set(fileNodes(anatomy).compactMap { $0.attribute("Standard Location") })
        XCTAssertEqual(locations, ["System Resource", "Temporary", "Mounted Volume"])
    }

    // MARK: Evidence and confidence

    func testTheOpensEdgeEvidenceIsADirectKernelObservation() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 17, path: "/tmp/x.db")], of: main),
        ])
        let edge = try XCTUnwrap(opens(anatomy).first)
        let evidence = try XCTUnwrap(edge.evidence.first)
        XCTAssertEqual(evidence.kind, .openFileDescriptor)
        XCTAssertEqual(evidence.source, .openFiles)
        XCTAssertEqual(evidence.strength, .decisive)
        XCTAssertEqual(evidence.polarity, .supports)
        XCTAssertTrue(evidence.detail.contains("file descriptor 17"))
        XCTAssertEqual(edge.confidence, .confirmed,
                       "The kernel named the process, the descriptor and the object.")
    }

    /// The old contributor could not tell four helpers of one name apart and downgraded its own
    /// evidence to say so. With identities there is nothing to downgrade.
    func testAttributionNoLongerCostsConfidenceWhenNamesRepeat() throws {
        let helpers = (101...104).map { process(pid_t($0), name: "Fixture Helper",
                                                component: "Contents/MacOS/Helper") }
        var readings = helpers.map { reading([], of: $0) }
        readings[2] = reading([descriptor(pid: 103, fd: 3, path: "/tmp/x.db")], of: helpers[2])
        let anatomy = assemble(processes: helpers, readings: readings)
        let edge = try XCTUnwrap(opens(anatomy).first)
        XCTAssertEqual(edge.confidence, .confirmed)
        XCTAssertEqual(edge.evidence[0].strength, .decisive)
    }

    func testLocationEvidenceIsNotFoldedIntoTheDescriptorObservation() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "\(Self.home)/Library/Caches/Fixture/x")],
                    of: main),
        ])
        let edge = try XCTUnwrap(opens(anatomy).first)
        for evidence in edge.evidence {
            XCTAssertEqual(evidence.kind, .openFileDescriptor)
            XCTAssertNotEqual(evidence.kind, .fileLocation,
                              "Where a file is and who has it open are two claims, not one.")
        }
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(file.attribute("Standard Location"), "Cache",
                       "The location travels as context on the node instead.")
    }

    func testCoverageDoesNotAlterTheConfidenceOfWhatWasObserved() throws {
        let main = process(101, name: "Fixture")
        let refused = (102...105).map { process(pid_t($0), name: "Helper \($0)",
                                                component: "Contents/MacOS/Helper") }
        let anatomy = assemble(processes: [main] + refused, readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/x.db")], of: main),
        ] + refused.map { absentReading(.accessRestricted(because: "Refused."), of: $0) })
        let edge = try XCTUnwrap(opens(anatomy).first)
        XCTAssertEqual(edge.confidence, .confirmed,
                       "One process in five answered, and what it said is as certain as ever.")
    }

    // MARK: Lifetime

    func testTheOpensEdgeIsARuntimeEdgeWithALifetime() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/x.db")], of: main),
        ])
        let edge = try XCTUnwrap(opens(anatomy).first)
        XCTAssertNotNil(edge.observation, "An open descriptor is an observation with a time.")
        XCTAssertTrue(AnatomyRelationshipType.opens.isRuntime)
        XCTAssertTrue(anatomy.runtimeRelationships.contains { $0.id == edge.id })
        XCTAssertTrue(anatomy.staticRelationships.allSatisfy { $0.type != .opens })
    }

    /// Each assembly is built from the snapshot it is given, so a file that has since been
    /// closed is simply not in the next graph.
    func testTheGraphIsTheCurrentSnapshotRatherThanAnAccumulation() {
        let main = process(101, name: "Fixture")
        let before = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/gone.db", inode: 1)], of: main),
        ])
        XCTAssertEqual(fileNodes(before).count, 1)
        let after = assemble(processes: [main], readings: [reading([], of: main)])
        XCTAssertTrue(fileNodes(after).isEmpty,
                      "The closed file is not carried forward into a later reading.")
    }

    // MARK: Deleted but open

    func testADeletedButOpenObjectIsAnOrdinaryNodeSayingWhatHappenedToItsName() throws {
        let main = process(101, name: "Fixture")
        let anatomy = assemble(processes: [main], readings: [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/vanished.db", inode: 77, links: 0)],
                    of: main),
        ])
        let file = try XCTUnwrap(fileNodes(anatomy).first)
        XCTAssertEqual(file.attribute("Directory Entry"), "Removed while still open")
        XCTAssertEqual(file.title, "vanished.db", "Still a file, not a missing or broken one.")
        XCTAssertEqual(opens(anatomy).count, 1)
    }

    // MARK: Independence from the legacy projection

    func testTheGraphIsTheSameWhateverOrderTheReadingsArriveIn() {
        let main = process(101, name: "Fixture")
        let helper = process(102, name: "Fixture Helper", component: "Contents/MacOS/Helper")
        let readings = [
            reading([descriptor(pid: 101, fd: 3, path: "/tmp/z.db", inode: 9)], of: main),
            reading([descriptor(pid: 102, fd: 3, path: "/tmp/a.db", inode: 1)], of: helper),
        ]
        let forwards = assemble(processes: [main, helper], readings: readings)
        let backwards = assemble(processes: [helper, main], readings: readings.reversed())
        XCTAssertEqual(fileNodes(forwards).map(\.id).sorted(),
                       fileNodes(backwards).map(\.id).sorted())
        XCTAssertEqual(opens(forwards).map(\.id).sorted(), opens(backwards).map(\.id).sorted())
    }
}
