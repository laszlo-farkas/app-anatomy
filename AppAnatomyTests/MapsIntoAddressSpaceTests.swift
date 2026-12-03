import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// What the graph may say about a file a process has mapped, and what it may not.
///
/// A mapping is an arrangement with the virtual memory system. It says the object is in the
/// address space; it does not say the process read it, wrote it, loaded it, needs it, opened it or
/// put it there. The kernel maps the main executable and dyld at exec time, and a forked child
/// inherits its parent's address space, so even "this process did the mapping" is more than the
/// observation carries.
final class MapsIntoAddressSpaceTests: XCTestCase {
    private let moment = Date(timeIntervalSince1970: 1_700_000_000)
    private let bundle = URL(fileURLWithPath: "/Applications/Fixture.app")

    private func identity(_ pid: pid_t) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: moment)
    }

    private func object(_ inode: UInt64, device: UInt32 = 1) -> FileObjectIdentity {
        FileObjectIdentity(deviceID: device, inode: inode)
    }

    private func process(_ pid: pid_t, name: String = "Fixture") -> RunningProcess {
        RunningProcess(
            identity: identity(pid), parentID: 1, name: name,
            executableURL: URL(fileURLWithPath: "/Applications/Fixture.app/Contents/MacOS/Fixture"),
            component: "Contents/MacOS/Fixture", classification: .main,
            ownership: .embedded(component: "Contents/MacOS/Fixture", bundleName: "Fixture.app",
                                 classification: .main))
    }

    private func mapping(_ pid: pid_t, _ object: FileObjectIdentity, address: UInt64 = 0x1000,
                         protection: UInt32 = 1, links: UInt16 = 1,
                         path: String = "/Applications/Fixture.app/Contents/Frameworks/Shared.dylib")
        -> MemoryMapping {
        MemoryMapping(process: identity(pid), object: object, path: path, address: address,
                      size: 4_096, fileOffset: 0, protection: protection, shareMode: 2,
                      linkCount: links, observedAt: moment)
    }

    private func reading(_ pid: pid_t, _ mappings: [MemoryMapping],
                         endedEarly: String? = nil) -> ProcessMappingReading {
        ProcessMappingReading(
            process: identity(pid), processName: "Fixture", component: "Contents/MacOS/Fixture",
            mappings: .known(mappings, .observed("Walked for the test.", by: .openFiles)),
            endedEarly: endedEarly, observedAt: moment)
    }

    private func refused(_ pid: pid_t) -> ProcessMappingReading {
        ProcessMappingReading(
            process: identity(pid), processName: "Fixture", component: nil,
            mappings: .absent(.accessRestricted(because: "macOS refused.")), observedAt: moment)
    }

    /// Assembles the anatomy the way the engine does, from snapshots a caller already holds.
    private func assemble(processes: [RunningProcess], readings: [ProcessMappingReading],
                          openFiles: OpenFileSnapshot = .empty) -> ApplicationAnatomy {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: bundle.path))
        builder.add(RuntimeAnatomyContributor(
            processes: ProcessSnapshot(processes: processes, capturedAt: moment, issues: []),
            openFiles: openFiles,
            memoryMappings: MemoryMappingSnapshot(applicationURL: bundle, readings: readings,
                                                  startedAt: moment, completedAt: moment + 1),
            applicationURL: bundle).facts())
        return builder.build()
    }

    private func mappingEdges(_ anatomy: ApplicationAnatomy) -> [AnatomyRelationship] {
        anatomy.relationships.filter { $0.type == .mapsIntoAddressSpace }
    }

    // MARK: One edge per process and object

    func testOneRegionProducesOneRelationship() throws {
        let anatomy = assemble(processes: [process(101)],
                               readings: [reading(101, [mapping(101, object(100))])])
        XCTAssertEqual(mappingEdges(anatomy).count, 1)
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        XCTAssertEqual(edge.evidence.count, 1)
        XCTAssertEqual(edge.confidence, .confirmed)
    }

    /// The requirement the whole feature turns on. Visual Studio Code's walk returns six figures of
    /// regions describing roughly a hundred objects; the graph has to grow with the objects.
    func testManyRegionsOfOneObjectProduceOneRelationshipWithManyReasons() throws {
        let regions = (0..<64).map { mapping(101, object(100), address: UInt64(0x1000 * ($0 + 1))) }
        let anatomy = assemble(processes: [process(101)], readings: [reading(101, regions)])
        XCTAssertEqual(mappingEdges(anatomy).count, 1, "One process, one object, one edge.")
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        XCTAssertEqual(edge.evidence.count, 64, "Every region survives as its own reason.")
        XCTAssertEqual(edge.confidence, .confirmed)
    }

    func testOneObjectMappedByTwoProcessesProducesTwoRelationships() {
        let shared = object(100)
        let anatomy = assemble(
            processes: [process(101), process(102, name: "Fixture Helper")],
            readings: [reading(101, [mapping(101, shared)]), reading(102, [mapping(102, shared)])])
        XCTAssertEqual(mappingEdges(anatomy).count, 2)
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1,
                       "Two processes, one object, one node.")
    }

    func testOneProcessMappingTwoObjectsProducesTwoRelationships() {
        let anatomy = assemble(
            processes: [process(101)],
            readings: [reading(101, [mapping(101, object(100), address: 0x1000),
                                     mapping(101, object(200), address: 0x2000)])])
        XCTAssertEqual(mappingEdges(anatomy).count, 2)
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 2)
    }

    /// Nothing between a region and a node: the graph gains objects, never addresses or pages.
    func testNoRegionEntityAndNoRegionRelationshipIsCreated() {
        let regions = (0..<32).map { mapping(101, object(100), address: UInt64(0x1000 * ($0 + 1))) }
        let anatomy = assemble(processes: [process(101)], readings: [reading(101, regions)])
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1)
        XCTAssertEqual(anatomy.relationships.count { $0.type == .mapsIntoAddressSpace }, 1)
        for entity in anatomy.entities {
            XCTAssertFalse(entity.title.hasPrefix("0x"), "A region is not a thing to point at.")
        }
    }

    // MARK: Identity

    func testTheTargetIsIdentifiedByDeviceAndInodeRatherThanByPath() throws {
        let anatomy = assemble(processes: [process(101)],
                               readings: [reading(101, [mapping(101, object(100))])])
        let file = try XCTUnwrap(anatomy.entities(ofType: .file).first)
        XCTAssertEqual(file.identity.filesystemObject, object(100))
        XCTAssertNil(file.identity.canonicalPath,
                     "A path identity would merge two objects reported at one name.")
        XCTAssertNil(file.identity.identifier,
                     "And a rendered dev:inode string would be a name, not an identity.")
    }

    /// One inode number on two devices is two objects.
    func testTheDeviceParticipatesInTheTargetIdentity() {
        let anatomy = assemble(
            processes: [process(101)],
            readings: [reading(101, [mapping(101, object(100, device: 1), address: 0x1000),
                                     mapping(101, object(100, device: 2), address: 0x2000)])])
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 2)
        XCTAssertEqual(mappingEdges(anatomy).count, 2)
    }

    func testTheProcessEndpointUsesTheWholeIdentityAndNeverTheNumberAlone() throws {
        let anatomy = assemble(processes: [process(101)],
                               readings: [reading(101, [mapping(101, object(100))])])
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        let source = try XCTUnwrap(anatomy.entity(edge.source))
        XCTAssertEqual(source.identity.processIdentity, identity(101))
        XCTAssertEqual(source.identity.processIdentity?.isStable, true,
                       "The start time is part of which execution this is.")
    }

    // MARK: Open and mapped are two observations of one object

    func testAnObjectHeldOpenAndMappedIsOneNodeWithTwoRelationships() throws {
        let shared = object(100)
        let descriptor = OpenFileDescriptor(
            process: identity(101), descriptor: 7, path: "/tmp/shared.dylib", isPathComplete: true,
            kind: .regularFile, object: shared, linkCount: 1, sizeBytes: 2_048,
            access: .absent(.unknown(because: "Not the subject of this test.")), observedAt: moment)
        let openFiles = OpenFileSnapshot(
            applicationURL: bundle,
            readings: [ProcessFileReading(
                process: identity(101), processName: "Fixture", component: "Contents/MacOS/Fixture",
                descriptors: .known([descriptor], .observed("Read for the test.", by: .openFiles)),
                listedDescriptorCount: 1, socketDescriptorCount: 0, observedAt: moment)],
            startedAt: moment, completedAt: moment)
        let anatomy = assemble(processes: [process(101)],
                               readings: [reading(101, [mapping(101, shared)])],
                               openFiles: openFiles)

        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1,
                       "One object seen two ways is one node.")
        let file = try XCTUnwrap(anatomy.entities(ofType: .file).first)
        let types = Set(anatomy.relationships(touching: file.id).map(\.type))
        XCTAssertEqual(types, [.opens, .mapsIntoAddressSpace],
                       "Two observations, kept as two relationships.")
    }

    // MARK: Deleted but mapped

    /// An object whose last directory entry is gone is still an object and is still mapped.
    func testAnObjectWithNoRemainingNameStillMaps() throws {
        let anatomy = assemble(
            processes: [process(101)],
            readings: [reading(101, [mapping(101, object(100), links: 0, path: "")])])
        let file = try XCTUnwrap(anatomy.entities(ofType: .file).first)
        XCTAssertEqual(file.identity.filesystemObject, object(100))
        XCTAssertNil(file.url, "There is no name to point at, and none is needed.")
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        XCTAssertEqual(edge.confidence, .confirmed,
                       "The mapping was observed; the missing name says nothing about it.")
        XCTAssertNil(edge.evidence.first { $0.kind == .filesystemIdentity },
                     "Filesystem correspondence answers a different question and is not consulted.")
    }

    // MARK: Partial readings

    func testAPartialWalkAddsOneQualificationAndKeepsTheEdgeConfirmed() throws {
        let regions = [mapping(101, object(100), address: 0x1000),
                       mapping(101, object(100), address: 0x2000),
                       mapping(101, object(100), address: 0x3000)]
        let anatomy = assemble(
            processes: [process(101)],
            readings: [reading(101, regions,
                               endedEarly: "Fixture (PID 101) exited while its regions were being read, after 3 regions. What was read stands; whether it is all of them is not known.")])
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        XCTAssertEqual(edge.confidence, .confirmed,
                       "An incomplete enumeration says nothing about what it did return.")
        XCTAssertEqual(edge.evidence.count { $0.polarity == .supports }, 3)
        XCTAssertEqual(edge.evidence.count { $0.polarity == .context }, 1,
                       "Once for the edge, not once per region.")
        XCTAssertTrue(edge.evidence.contains { $0.detail.contains("whether it is all of them is not known") })
        XCTAssertEqual(edge.observation?.observedAt, moment)
        XCTAssertNil(edge.observation?.heldSince)
    }

    func testACompleteWalkAddsNoQualification() throws {
        let anatomy = assemble(processes: [process(101)],
                               readings: [reading(101, [mapping(101, object(100))])])
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        XCTAssertEqual(edge.evidence.count { $0.polarity == .context }, 0,
                       "Reaching the end of the address space is how a walk finishes, not a caveat.")
    }

    func testAProcessThatReturnedNothingProducesNoRelationship() {
        let anatomy = assemble(processes: [process(101)], readings: [refused(101)])
        XCTAssertTrue(mappingEdges(anatomy).isEmpty,
                      "A refusal has no observation to qualify, so it is not an edge with a caveat.")
        XCTAssertTrue(anatomy.entities(ofType: .file).isEmpty)
    }

    func testNoSnapshotMeansNoRelationshipsRatherThanAnEmptyClaim() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: bundle.path))
        builder.add(RuntimeAnatomyContributor(
            processes: ProcessSnapshot(processes: [process(101)], capturedAt: moment, issues: []),
            applicationURL: bundle).facts())
        XCTAssertTrue(mappingEdges(builder.build()).isEmpty)
    }

    // MARK: Time

    func testTheEdgeSaysWhenItWasReadAndNothingAboutDuration() throws {
        let anatomy = assemble(processes: [process(101)],
                               readings: [reading(101, [mapping(101, object(100))])])
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        XCTAssertEqual(edge.observation?.observedAt, moment)
        XCTAssertNil(edge.observation?.heldSince,
                     "Nothing reports when a region was mapped, so nothing may say it.")
        XCTAssertTrue(edge.type.isRuntime)
    }

    // MARK: Wording

    func testBothDirectionsReadTruthfully() {
        XCTAssertEqual(AnatomyRelationshipType.mapsIntoAddressSpace.rawValue, "Maps Into Address Space")
        XCTAssertEqual(AnatomyRelationshipType.mapsIntoAddressSpace.inverseLabel, "Mapped Into")
        // "Memory" would invite the reading this feature is most often misread as: address space
        // is not residency, and the pane has said so since it shipped.
        XCTAssertFalse(AnatomyRelationshipType.mapsIntoAddressSpace.rawValue.lowercased().contains("memory"))
    }

    /// An executable mapping is pages the process may execute. It is not a loaded library, not a
    /// dependency and not a use.
    ///
    /// Scanned over the *asserting* clause only. The sentence ends by denying exactly these words
    /// — "not that the process read it, wrote it, loaded it or needs it" — and a scan that cannot
    /// tell a denial from an assertion would reject the product's own disclaimer. The denial is
    /// asserted separately below, so both halves are genuinely checked.
    func testAnExecutableMappingDoesNotBecomeLoadingOrDependency() throws {
        let anatomy = assemble(
            processes: [process(101)],
            readings: [reading(101, [mapping(101, object(100), protection: 0x5)])])
        let edge = try XCTUnwrap(mappingEdges(anatomy).first)
        let detail = try XCTUnwrap(edge.evidence.first).detail
        let disclaimer = "A mapping says the object is in the address space,"
        let asserted = (detail.components(separatedBy: disclaimer).first ?? "").lowercased()

        XCTAssertTrue(asserted.contains("protection r-x"), "The pages are executable, and it says so.")
        for word in ["loaded", "loads", "depends", "requires", "needs", "uses", "executed",
                     "read", "wrote"] {
            XCTAssertFalse(asserted.contains(word), "\"\(word)\" is asserted in: \(asserted)")
        }
        XCTAssertTrue(detail.hasSuffix("not that the process read it, wrote it, loaded it or needs it."),
                      "And the denial is there in full.")
    }

    func testEveryReasonStatesWhatAMappingDoesNotEstablish() {
        let anatomy = assemble(
            processes: [process(101)],
            readings: [reading(101, [mapping(101, object(100), address: 0x1000),
                                     mapping(101, object(100), address: 0x2000)])])
        for edge in mappingEdges(anatomy) {
            for reason in edge.evidence where reason.polarity == .supports {
                XCTAssertTrue(reason.detail.contains("not that the process read it"), reason.detail)
                XCTAssertTrue(reason.detail.contains("of address space"),
                              "Address space, never a bare size that reads as memory used.")
            }
        }
    }
}
