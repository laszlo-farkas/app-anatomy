import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// When a file the application ships and a file a process is holding are one entity.
///
/// The product observes both sides and has done since Step 12, and until now it could not say
/// they were the same file: the bundle knows a path, the kernel knows a device and an inode, and
/// nothing joined them. What joins them is a single observation — the bundle name was resolved
/// during this reading and led to *this* object — and the whole of this file exists to hold that
/// rule to its exact width.
///
/// The rule, stated once: two observations resolve to one entity if and only if a path resolved
/// to a `FileObjectIdentity` during the inspection, that identity equals the one the kernel
/// reported, and an entity already stands at that path. A path chooses which observation to
/// consult. Nothing but the object decides.
final class FilesystemUnificationTests: XCTestCase {
    private let moment = Date(timeIntervalSince1970: 1_700_000_000)
    private let later = Date(timeIntervalSince1970: 1_700_003_600)
    private let bundle = URL(fileURLWithPath: "/Applications/Fixture.app")
    private let libraryPath = "/Applications/Fixture.app/Contents/Frameworks/Shared.dylib"
    private let executablePath = "/Applications/Fixture.app/Contents/MacOS/Fixture"

    private func object(_ inode: UInt64, device: UInt32 = 1) -> FileObjectIdentity {
        FileObjectIdentity(deviceID: device, inode: inode)
    }

    private func identity(_ pid: pid_t) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: moment)
    }

    private func process(_ pid: pid_t, name: String = "Fixture") -> RunningProcess {
        RunningProcess(
            identity: identity(pid), parentID: 1, name: name,
            executableURL: URL(fileURLWithPath: executablePath),
            component: "Contents/MacOS/Fixture", classification: .main,
            ownership: .embedded(component: "Contents/MacOS/Fixture", bundleName: "Fixture.app",
                                 classification: .main))
    }

    private func mapping(_ pid: pid_t, _ object: FileObjectIdentity, path: String,
                         address: UInt64 = 0x1000, links: UInt16 = 1) -> MemoryMapping {
        MemoryMapping(process: identity(pid), object: object, path: path, address: address,
                      size: 4_096, fileOffset: 0, protection: 5, shareMode: 2,
                      linkCount: links, observedAt: moment)
    }

    private func descriptor(_ pid: pid_t, _ object: FileObjectIdentity, path: String,
                            links: UInt16 = 1) -> OpenFileDescriptor {
        OpenFileDescriptor(process: identity(pid), descriptor: 7, path: path, isPathComplete: true,
                           kind: .regularFile, object: object, linkCount: links, sizeBytes: 4_096,
                           access: OpenFileInspector.accessMode(0x1), observedAt: moment)
    }

    /// What the filesystem is pretending to say. Every interesting case here — a name that leads
    /// somewhere else, a name that leads nowhere, a name nobody may resolve — is impossible to
    /// arrange reliably on a real disk inside a test, which is the reason the seam exists.
    private func resolver(_ table: [String: FilesystemIdentityObservation.Outcome])
        -> FilesystemIdentityResolver {
        { path in table[path] ?? .notEstablished(.unknown(because: "Not in the fixture.")) }
    }

    /// One static entity at a path, described the way a contributor describes it.
    private func shipped(_ path: String, type: AnatomyEntityType = .dynamicLibrary,
                         title: String? = nil) -> AnatomyEntity {
        AnatomyEntity.make(
            type: type, title: title ?? (path as NSString).lastPathComponent,
            identity: AnatomyIdentity(canonicalPath: path, componentID: path),
            source: .bundle, url: URL(fileURLWithPath: path))
    }

    /// Assembles the graph the way the engine does: static facts first, runtime facts last.
    private func assemble(shipped statics: [AnatomyEntity],
                          declares: [(AnatomyEntity.ID, AnatomyEntity.ID)] = [],
                          processes: [RunningProcess],
                          mappings: [MemoryMapping] = [],
                          descriptors: [OpenFileDescriptor] = [],
                          filesystem: [String: FilesystemIdentityObservation.Outcome],
                          unify: Bool = true, runtimeFirst: Bool = false)
        -> ApplicationAnatomy {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: bundle.path))
        let application = AnatomyEntity.make(
            type: .application, title: "Fixture.app",
            identity: AnatomyIdentity(canonicalPath: bundle.path, componentID: "."),
            source: .bundle, url: bundle)
        var structure: [AnatomyRelationship] = statics.map {
            AnatomyRelationship(
                from: application.id, to: $0.id, type: .contains,
                evidence: [RelationshipEvidence(.physicalContainment, from: .bundle,
                                                detail: "The bundle contains it.", strength: .decisive)])
        }
        structure += declares.map { source, target in
            AnatomyRelationship(
                from: source, to: target, type: .linksTo,
                evidence: [RelationshipEvidence(.machODependency, from: .machO,
                                                detail: "A load command names it.", strength: .decisive)])
        }
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [application] + statics,
                                 relationships: structure))

        let resolver = resolver(filesystem)
        let readings = Dictionary(grouping: mappings, by: \.process).map { process, regions in
            ProcessMappingReading(
                process: process, processName: "Fixture", component: "Contents/MacOS/Fixture",
                mappings: .known(regions, .observed("Walked for the test.", by: .openFiles)),
                observedAt: moment)
        }
        let fileReadings = Dictionary(grouping: descriptors, by: \.process).map { process, held in
            ProcessFileReading(
                process: process, processName: "Fixture", component: "Contents/MacOS/Fixture",
                descriptors: .known(held, .observed("Read for the test.", by: .openFiles)),
                listedDescriptorCount: held.count, socketDescriptorCount: 0, observedAt: moment)
        }
        var runtime = RuntimeAnatomyContributor(
            processes: ProcessSnapshot(processes: processes, capturedAt: moment, issues: []),
            openFiles: OpenFileSnapshot(applicationURL: bundle, readings: fileReadings,
                                        startedAt: moment, completedAt: moment + 1,
                                        resolver: resolver),
            memoryMappings: MemoryMappingSnapshot(applicationURL: bundle, readings: readings,
                                                  startedAt: moment, completedAt: moment + 1,
                                                  resolver: resolver),
            applicationURL: bundle).facts()
        if !unify { runtime.filesystemIdentities = [] }
        if runtimeFirst {
            var reordered = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: bundle.path))
            reordered.add(runtime)
            reordered.add(AnatomyFacts(analyzer: .bundle, entities: [application] + statics,
                                       relationships: structure))
            return reordered.build()
        }
        builder.add(runtime)
        return builder.build()
    }

    private func entity(_ anatomy: ApplicationAnatomy, atPath path: String) -> AnatomyEntity? {
        anatomy.entities.first { $0.identity.canonicalPath == path }
    }

    private func edgeTypes(_ anatomy: ApplicationAnatomy, at id: AnatomyEntity.ID)
        -> Set<AnatomyRelationshipType> {
        Set(anatomy.relationships.filter { $0.source == id || $0.target == id }.map(\.type))
    }

    // MARK: 1 — the rule itself

    /// The same object under the same name is one entity, and it is the *static* entity that
    /// survives: the file the application ships, now carrying what a process was seen doing
    /// with it. A runtime observation never turns a component into a file.
    func testAShippedFileAndTheObjectAProcessMappedAreOneEntity() throws {
        let shared = object(500)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101)],
            mappings: [mapping(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])

        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertEqual(library.type, .dynamicLibrary, "The static classification survives.")
        XCTAssertEqual(library.identity.filesystemObject, shared)
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 0,
                       "One file, one node — not a component and a file beside it.")
        XCTAssertTrue(edgeTypes(anatomy, at: library.id).contains(.mapsIntoAddressSpace))
        XCTAssertTrue(edgeTypes(anatomy, at: library.id).contains(.contains))
    }

    // MARK: 2, 3 — what equality means

    /// The replacement case, and the reason the rule is about objects rather than names. The
    /// name now leads to the new object; a process is still holding the old one. Two objects,
    /// two entities, and the graph says so rather than quietly picking one.
    func testANameThatLeadsToADifferentObjectDoesNotUnify() throws {
        let held = object(500)
        let onDisk = object(900)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101)],
            mappings: [mapping(101, held, path: libraryPath)],
            filesystem: [libraryPath: .identified(onDisk)])

        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertEqual(library.identity.filesystemObject, onDisk,
                       "The name leads where it leads, and that is what the entity records.")
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1,
                       "The object still mapped is its own entity, because it is its own object.")
        let mapped = try XCTUnwrap(anatomy.entities(ofType: .file).first)
        XCTAssertEqual(mapped.identity.filesystemObject, held)
        XCTAssertNil(mapped.identity.canonicalPath,
                     "A held object never acquires the name that stopped leading to it.")
        XCTAssertFalse(edgeTypes(anatomy, at: library.id).contains(.mapsIntoAddressSpace))
    }

    /// An inode number is only an identity within a volume. Two filesystems handing out the same
    /// number are two objects, and the comparison is over both fields or it is worthless.
    func testTheSameInodeOnADifferentDeviceIsADifferentObject() throws {
        let held = object(500, device: 1)
        let onDisk = object(500, device: 2)
        XCTAssertNotEqual(held, onDisk)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101)],
            mappings: [mapping(101, held, path: libraryPath)],
            filesystem: [libraryPath: .identified(onDisk)])

        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertFalse(edgeTypes(anatomy, at: library.id).contains(.mapsIntoAddressSpace))
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1)
    }

    // MARK: 4, 5 — two names for one object, and one name that is not an object

    /// A hard link is one object with two directory entries. Both names are kept, and neither is
    /// promoted to being the object's real name, because for a file with two names there is no
    /// such thing.
    func testHardLinkNamesAreBothKeptAndTheObjectIsStillOneEntity() throws {
        let temporary = try temporaryDirectory()
        let original = temporary.appendingPathComponent("original").path
        let alias = temporary.appendingPathComponent("alias").path
        FileManager.default.createFile(atPath: original, contents: Data("x".utf8))
        try FileManager.default.linkItem(atPath: original, toPath: alias)

        let first = FilesystemIdentityObservation.observe(original, at: moment)
        let second = FilesystemIdentityObservation.observe(alias, at: moment)
        XCTAssertEqual(first.identity, second.identity,
                       "Two names, one object. That is what a hard link is.")

        // And in the graph: two descriptors on one object reached through two names are one
        // node, with both names recorded on it.
        let held = try XCTUnwrap(first.identity)
        let anatomy = assemble(
            shipped: [],
            processes: [process(101)],
            descriptors: [descriptor(101, held, path: original, links: 2),
                          descriptor(101, held, path: alias, links: 2)],
            filesystem: [:])
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1)
        let file = try XCTUnwrap(anatomy.entities(ofType: .file).first)
        let names = file.attributes.filter { $0.name.hasPrefix("Path") }.map(\.value)
        XCTAssertEqual(Set(names), [original, alias], "Neither name is chosen over the other.")
    }

    /// `stat` and not `lstat`, still. A runtime observation is always of the object a name
    /// resolved to, never of a link, so identifying the link would compare the bundle's symlink
    /// against an object no process can ever be holding.
    func testANameIsResolvedThroughItsLinkToTheObjectTheKernelWouldReport() throws {
        let temporary = try temporaryDirectory()
        let real = temporary.appendingPathComponent("real").path
        let link = temporary.appendingPathComponent("link").path
        FileManager.default.createFile(atPath: real, contents: Data("x".utf8))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)

        let target = FilesystemIdentityObservation.observe(real, at: moment)
        let throughLink = FilesystemIdentityObservation.observe(link, at: moment)
        XCTAssertEqual(throughLink.identity, target.identity,
                       "The name leads to the object, and the object is what a process holds.")

        var linkStatus = stat()
        XCTAssertEqual(lstat(link, &linkStatus), 0)
        XCTAssertNotEqual(linkStatus.st_ino, target.identity?.inode,
                          "The link is its own object, and it is not the one anything maps.")
    }

    // MARK: 6 — a name that leads nowhere

    /// Deleted but still mapped. The last directory entry is gone, so the name resolves to
    /// nothing — which is an answer about the *name*, and says nothing about the object a
    /// process is still holding. Silence is not equality and it is not inequality either.
    func testAnObjectWhoseNameLeadsNowhereDoesNotMergeIntoThatName() throws {
        let held = object(500)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101)],
            mappings: [mapping(101, held, path: libraryPath, links: 0)],
            filesystem: [libraryPath: .nameResolvedToNothing])

        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertNil(library.identity.filesystemObject,
                     "A name that led nowhere named no object, so none is recorded.")
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1,
                       "The object outlives its name and stays an entity of its own.")
        XCTAssertFalse(edgeTypes(anatomy, at: library.id).contains(.mapsIntoAddressSpace))
    }

    /// And a question that could not be asked is not an answer either. This is the state that
    /// must never collapse into "different object": nothing was established, so nothing follows.
    func testANameThatCouldNotBeResolvedEstablishesNothingEitherWay() throws {
        let held = object(500)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101)],
            mappings: [mapping(101, held, path: libraryPath)],
            filesystem: [libraryPath: .notEstablished(.accessRestricted(because: "macOS refused."))])

        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertNil(library.identity.filesystemObject)
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1)
    }

    // MARK: 7, 8 — one object, several observations

    /// Open, mapped and shipped are three observations of one file. The point of identity is
    /// that they arrive at one node; the point of everything else is that they stay three
    /// observations once they are there.
    func testOpenAndMappedAndShippedMeetOnOneEntity() throws {
        let shared = object(500)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101)],
            mappings: [mapping(101, shared, path: libraryPath)],
            descriptors: [descriptor(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])

        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 0)
        let types = edgeTypes(anatomy, at: library.id)
        XCTAssertTrue(types.isSuperset(of: [.contains, .opens, .mapsIntoAddressSpace]))
        XCTAssertEqual(anatomy.relationships.filter {
            ($0.source == library.id || $0.target == library.id) && $0.type.isRuntime
        }.count, 2, "Two runtime observations, two edges. Identity joins nodes, not claims.")
    }

    /// One file mapped by three processes is one node with three edges, not three nodes — and
    /// the shipped file is that node.
    func testOneShippedFileMappedByThreeProcessesIsOneEntityWithThreeEdges() throws {
        let shared = object(500)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101), process(102, name: "Helper"), process(103, name: "Renderer")],
            mappings: [mapping(101, shared, path: libraryPath),
                       mapping(102, shared, path: libraryPath),
                       mapping(103, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])

        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 0)
        XCTAssertEqual(anatomy.relationships.filter {
            $0.type == .mapsIntoAddressSpace && $0.target == library.id
        }.count, 3)
    }

    // MARK: 9 to 12 — the merge joins knowledge and never meaning

    /// The rule the whole step is held to. A unified entity carries a static edge and a runtime
    /// edge, and neither takes anything from the other: the evidence, the confidence and the
    /// times all stay on the relationship that earned them.
    func testEvidenceAndTimeStayOnTheRelationshipThatEarnedThem() throws {
        let shared = object(500)
        let anatomy = assemble(
            shipped: [shipped(libraryPath)],
            processes: [process(101)],
            mappings: [mapping(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])
        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))

        let contains = try XCTUnwrap(anatomy.relationships.first {
            $0.type == .contains && $0.target == library.id
        })
        XCTAssertNil(contains.observation,
                     "A static relationship does not gain a time because its endpoint has one.")
        XCTAssertEqual(contains.evidence.count, 1)
        XCTAssertEqual(contains.evidence.first?.source, .bundle)

        let mapped = try XCTUnwrap(anatomy.relationships.first {
            $0.type == .mapsIntoAddressSpace && $0.target == library.id
        })
        XCTAssertEqual(mapped.observation?.observedAt, moment)
        XCTAssertNil(mapped.observation?.heldSince,
                     "Nothing reports when a region entered an address space.")
        XCTAssertEqual(mapped.evidence.count, 1)
        XCTAssertEqual(mapped.evidence.first?.source, .openFiles)
        XCTAssertEqual(mapped.confidence, .confirmed)
        XCTAssertEqual(contains.confidence, .confirmed)
        XCTAssertTrue(mapped.type.isRuntime)
        XCTAssertFalse(contains.type.isRuntime)
    }

    /// A unified entity must not make the graph say a declaration was satisfied. Both facts are
    /// there; the sentence joining them is the reader's to think, not the product's to assert.
    func testAUnifiedEntityGainsNoRelationshipAndNoWordForLoading() throws {
        let shared = object(500)
        let main = shipped(executablePath, type: .executable, title: "Fixture")
        let library = shipped(libraryPath)
        let anatomy = assemble(
            shipped: [main, library],
            declares: [(main.id, library.id)],
            processes: [process(101)],
            mappings: [mapping(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])

        let unified = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        let types = edgeTypes(anatomy, at: unified.id)
        XCTAssertTrue(types.contains(.linksTo), "The declaration reaches this node.")
        XCTAssertTrue(types.contains(.mapsIntoAddressSpace), "So does the observation.")
        XCTAssertEqual(types.intersection([.linksTo, .mapsIntoAddressSpace, .contains]), types,
                       "And nothing else was invented to join them: \(types).")
        for word in ["Loads", "Depends On", "Declared And Mapped", "Satisfies", "Resolves To"] {
            XCTAssertNil(AnatomyRelationshipType(rawValue: word),
                         "\(word) would turn two observations into a conclusion.")
        }
    }

    // MARK: 13, 14, 15 — what may not join

    /// An observation about a name no entity stands at changes nothing. It does not create a
    /// node, so a runtime object never acquires a path for an identity by the back door.
    func testAnObservationAboutAnUnknownNameCreatesNothing() {
        var resolver = AnatomyEntityResolver()
        resolver.resolve(shipped(libraryPath))
        let before = resolver.count
        XCTAssertNil(resolver.observed(FilesystemIdentityObservation(
            path: "/Applications/Fixture.app/Contents/Frameworks/Absent.dylib",
            observedAt: moment, outcome: .identified(object(700)))))
        XCTAssertEqual(resolver.count, before)
    }

    /// Titles are not identity and never have been. Two things called the same thing, with no
    /// object in common, stay two things.
    func testMatchingNamesDoNotUnifyAnything() throws {
        let held = object(500)
        let anatomy = assemble(
            shipped: [shipped(libraryPath, title: "Shared.dylib")],
            processes: [process(101)],
            mappings: [mapping(101, held, path: "/tmp/elsewhere/Shared.dylib")],
            filesystem: [:])

        XCTAssertEqual(anatomy.entities(ofType: .file).count, 1)
        let library = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertNil(library.identity.filesystemObject)
        XCTAssertFalse(edgeTypes(anatomy, at: library.id).contains(.mapsIntoAddressSpace))
    }

    /// A Mach-O install name is not a path and resolves to no object. An unresolved dependency
    /// is therefore unreachable by this rule, whatever it is spelled like.
    func testAnUnresolvedInstallNameCannotBeJoinedToAnything() {
        var resolver = AnatomyEntityResolver()
        let unresolved = AnatomyEntity.make(
            type: .unresolvedDependency, title: "@rpath/Shared.dylib",
            identity: AnatomyIdentity(identifier: "@rpath/Shared.dylib"), source: .machO)
        resolver.resolve(unresolved)
        XCTAssertNil(resolver.observed(FilesystemIdentityObservation(
            path: "@rpath/Shared.dylib", observedAt: moment, outcome: .identified(object(500)))))
        XCTAssertNil(resolver.entity(unresolved.id)?.identity.filesystemObject)
    }

    // MARK: 16 — the divergence states stay four states

    /// Same object, different object, no object, nothing established. The panes have said these
    /// apart since Step 8 and still do; what is new is that the graph now distinguishes the
    /// first two as well. None of the four may collapse into any other.
    func testTheFourAnswersRemainFourAnswers() {
        let held = object(500)
        let observed = FilesystemIdentityObservation(path: libraryPath, observedAt: moment,
                                                     outcome: .identified(held))
        XCTAssertEqual(observed.correspondence(with: held, runtimeObservedAt: later),
                       .sameObject(held, pathObservedAt: moment, runtimeObservedAt: later))

        let elsewhere = FilesystemIdentityObservation(path: libraryPath, observedAt: moment,
                                                      outcome: .identified(object(900)))
        XCTAssertTrue(elsewhere.correspondence(with: held, runtimeObservedAt: later)
            .namesADifferentObject)
        XCTAssertEqual(elsewhere.correspondence(with: held, runtimeObservedAt: later).badge,
                       "Name leads elsewhere")

        let nothing = FilesystemIdentityObservation(path: libraryPath, observedAt: moment,
                                                    outcome: .nameResolvedToNothing)
        XCTAssertEqual(nothing.correspondence(with: held, runtimeObservedAt: later), .noObjectAtPath)

        let silent = FilesystemIdentityObservation(
            path: libraryPath, observedAt: moment,
            outcome: .notEstablished(.accessRestricted(because: "macOS refused.")))
        XCTAssertFalse(silent.correspondence(with: held, runtimeObservedAt: later)
            .namesADifferentObject,
            "Not knowing is not a finding about the object.")
        XCTAssertNil(silent.correspondence(with: held, runtimeObservedAt: later).badge)
    }

    // MARK: 17 — the merge says why it happened

    /// Step 7 fixed a resolution log that said "canonical path" about merges settled by
    /// something else. A merge settled by device and inode has to say device and inode.
    func testTheMergeReportsFilesystemIdentityAndNeverAPath() throws {
        var resolver = AnatomyEntityResolver()
        let shared = object(500)
        resolver.resolve(shipped(libraryPath))
        resolver.observed(FilesystemIdentityObservation(path: libraryPath, observedAt: moment,
                                                        outcome: .identified(shared)))
        resolver.resolve(AnatomyEntity.make(
            type: .file, title: "Shared.dylib",
            identity: AnatomyIdentity(filesystemObject: shared), source: .openFiles))

        XCTAssertEqual(resolver.count, 1)
        let resolution = try XCTUnwrap(resolver.resolutions.last)
        XCTAssertEqual(resolution.basis, .filesystemObject)
        XCTAssertEqual(resolution.basis.rawValue, "Filesystem object match")
        XCTAssertTrue(resolution.analyzers.contains(.bundle))
        XCTAssertTrue(resolution.analyzers.contains(.openFiles))
    }

    /// And the observation never overwrites an identity already established, so the first
    /// answer about a name is the one that stands.
    func testAnObservationNeverMovesAnIdentityAlreadyRecorded() throws {
        var resolver = AnatomyEntityResolver()
        let id = resolver.resolve(shipped(libraryPath))
        resolver.observed(FilesystemIdentityObservation(path: libraryPath, observedAt: moment,
                                                        outcome: .identified(object(500))))
        resolver.observed(FilesystemIdentityObservation(path: libraryPath, observedAt: later,
                                                        outcome: .identified(object(900))))
        XCTAssertEqual(resolver.entity(id)?.identity.filesystemObject, object(500))
    }

    // MARK: 18 — nothing downstream breaks

    /// Every edge has to end somewhere that exists. Resolution rewrites endpoints, and an export
    /// whose relationships point at ids no node carries is a document nobody can read.
    func testEveryExportedRelationshipStillEndsAtANodeThatExists() throws {
        let shared = object(500)
        let main = shipped(executablePath, type: .executable, title: "Fixture")
        let library = shipped(libraryPath)
        let anatomy = assemble(
            shipped: [main, library],
            declares: [(main.id, library.id)],
            processes: [process(101), process(102, name: "Helper")],
            mappings: [mapping(101, shared, path: libraryPath),
                       mapping(102, shared, path: libraryPath),
                       mapping(102, object(700), path: "/usr/lib/libSystem.B.dylib")],
            descriptors: [descriptor(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])

        let document = ApplicationAnatomyExport.document(anatomy)
        let ids = Set(document.nodes.map(\.id))
        for relationship in document.relationships {
            XCTAssertTrue(ids.contains(relationship.source), relationship.source)
            XCTAssertTrue(ids.contains(relationship.target), relationship.target)
        }
        XCTAssertEqual(Set(document.nodes.map(\.id)).count, document.nodes.count,
                       "One node per thing, and the same thing never twice.")
        let unified = try XCTUnwrap(document.nodes.first { $0.path == libraryPath })
        XCTAssertEqual(unified.filesystemObject, shared.description,
                       "A unified node exports both identities, in the fields that already exist.")
    }

    // MARK: 19, 20 — the whole rule, on one mixed reading

    /// Everything at once: a file that unifies, a file whose name now leads elsewhere, a file
    /// whose name leads nowhere, a file outside the bundle, and one shipped file nobody touched.
    /// No two entities may claim one object, and no entity may claim an object it was not
    /// observed to be.
    func testNoFalseMergeInAMixedReading() throws {
        let unified = object(500)
        let replaced = object(600)
        let onDisk = object(601)
        let deleted = object(700)
        let outside = object(800)
        let otherPath = "/Applications/Fixture.app/Contents/Frameworks/Other.dylib"
        let gonePath = "/Applications/Fixture.app/Contents/Resources/Temp.bin"
        let untouchedPath = "/Applications/Fixture.app/Contents/Frameworks/Quiet.dylib"

        let anatomy = assemble(
            shipped: [shipped(libraryPath), shipped(otherPath), shipped(untouchedPath)],
            processes: [process(101), process(102, name: "Helper")],
            mappings: [mapping(101, unified, path: libraryPath),
                       mapping(101, replaced, path: otherPath),
                       mapping(102, unified, path: libraryPath),
                       mapping(102, deleted, path: gonePath, links: 0),
                       mapping(102, outside, path: "/usr/lib/libSystem.B.dylib")],
            filesystem: [libraryPath: .identified(unified),
                         otherPath: .identified(onDisk),
                         gonePath: .nameResolvedToNothing])

        var claimed: [FileObjectIdentity: [String]] = [:]
        for entity in anatomy.entities {
            guard let object = entity.identity.filesystemObject else { continue }
            claimed[object, default: []].append(entity.id)
        }
        for (object, holders) in claimed {
            XCTAssertEqual(holders.count, 1, "\(object) is claimed by \(holders.count) entities.")
        }

        XCTAssertEqual(entity(anatomy, atPath: libraryPath)?.identity.filesystemObject, unified)
        XCTAssertEqual(entity(anatomy, atPath: otherPath)?.identity.filesystemObject, onDisk)
        XCTAssertNil(entity(anatomy, atPath: untouchedPath)?.identity.filesystemObject,
                     "A name nothing asked about stays a name.")

        // Four objects were observed at runtime; one of them became the shipped library, so
        // three remain objects of their own.
        let files = anatomy.entities(ofType: .file)
        XCTAssertEqual(Set(files.compactMap(\.identity.filesystemObject)),
                       [replaced, deleted, outside])
        for file in files {
            XCTAssertNil(file.identity.canonicalPath,
                         "\(file.title) took a path it was never observed to have.")
        }
    }

    // MARK: The merge must not invent a disagreement

    /// Found on 1Password while measuring this step. The bundle inspector answers "Location"
    /// with the folder a component sits in; the descriptor reading answered it with the standard
    /// place the path is in. Unified, one entity held both answers and `conflicts` reported two
    /// analyzers disagreeing — which they were not. Two questions are not a conflict, and the
    /// graph must not turn one into a finding.
    func testUnifyingDoesNotMakeTwoQuestionsLookLikeADisagreement() throws {
        let shared = object(500)
        var component = shipped(executablePath, type: .executable, title: "Fixture")
        component.add("Location", "Contents/MacOS", from: .bundle)
        component.add("Kind", "Application", from: .bundle)

        let anatomy = assemble(
            shipped: [component],
            processes: [process(101)],
            descriptors: [descriptor(101, shared, path: executablePath)],
            filesystem: [executablePath: .identified(shared)])

        let unified = try XCTUnwrap(entity(anatomy, atPath: executablePath))
        XCTAssertEqual(unified.identity.filesystemObject, shared, "Precondition: it unified.")
        XCTAssertEqual(unified.conflicts, [],
                       "A shipped file that is also an open file is not a disagreement.")
        XCTAssertEqual(unified.attribute("Location"), "Contents/MacOS")
        XCTAssertEqual(unified.attribute("Kind"), "Application")
        XCTAssertEqual(unified.attribute("Standard Location"), "Application Bundle")
        XCTAssertEqual(unified.attribute("Filesystem Kind"), VnodeKind.regularFile.rawValue)
    }

    /// And a real disagreement still is one, so the rename did not silence the mechanism.
    func testTwoAnalyzersAnsweringOneQuestionTwoWaysIsStillReported() {
        var entity = shipped(libraryPath)
        entity.add("Team Identifier", "AAAAAAAAAA", from: .codeSignature)
        entity.add("Team Identifier", "BBBBBBBBBB", from: .bundle)
        XCTAssertEqual(entity.conflicts, ["Team Identifier"])
    }

    // MARK: Identity unification must not leave a relationship pointing at itself

    /// The question this review started from. A relationship is a claim about two things; when
    /// resolution proves the two are one, "X links to X" and "X is contained in X" say nothing,
    /// and the builder has dropped such edges since before this step. What matters here is that
    /// unification never manufactures one — because dropping an edge also drops its evidence,
    /// and evidence that exists nowhere else must not vanish to keep a graph tidy.
    ///
    /// It cannot, and the reason is structural rather than lucky: unification only ever folds a
    /// `.file` entity into a path-identified one, and a `.file` entity is only ever the *target*
    /// of `opens` and `mapsIntoAddressSpace`, whose sources are processes. A process is
    /// identified by its execution and can never be a file.
    func testUnificationNeverMakesARelationshipPointAtItself() throws {
        let shared = object(500)
        let main = shipped(executablePath, type: .executable, title: "Fixture")
        let library = shipped(libraryPath)
        let anatomy = assemble(
            shipped: [main, library],
            declares: [(main.id, library.id)],
            processes: [process(101), process(102, name: "Helper")],
            mappings: [mapping(101, shared, path: libraryPath),
                       mapping(102, shared, path: libraryPath)],
            descriptors: [descriptor(101, shared, path: libraryPath),
                          descriptor(102, shared, path: executablePath)],
            filesystem: [libraryPath: .identified(shared), executablePath: .identified(object(501))])

        XCTAssertTrue(anatomy.relationships.allSatisfy { $0.source != $0.target },
                      "A relationship from an entity to itself claims nothing.")
        XCTAssertEqual(anatomy.entities(ofType: .file).count, 0, "Precondition: both unified.")
    }

    /// And nothing is lost on the way. Every relationship the contributors stated survives
    /// unification — the same edges, the same count, with endpoints rewritten onto the entity
    /// they turned out to belong to.
    func testUnifyingReroutesRelationshipsAndDiscardsNone() {
        let shared = object(500)
        let main = shipped(executablePath, type: .executable, title: "Fixture")
        let library = shipped(libraryPath)
        func build(_ unify: Bool) -> ApplicationAnatomy {
            assemble(shipped: [main, library], declares: [(main.id, library.id)],
                     processes: [process(101), process(102, name: "Helper")],
                     mappings: [mapping(101, shared, path: libraryPath),
                                mapping(102, shared, path: libraryPath),
                                mapping(102, object(700), path: "/usr/lib/libSystem.B.dylib")],
                     descriptors: [descriptor(101, shared, path: libraryPath)],
                     filesystem: [libraryPath: .identified(shared)], unify: unify)
        }
        let joined = build(true)
        let apart = build(false)

        XCTAssertEqual(joined.relationships.count, apart.relationships.count,
                       "Unification changes which entity an edge ends at, never whether it exists.")
        XCTAssertEqual(Set(joined.relationships.map(\.type)), Set(apart.relationships.map(\.type)))
        XCTAssertGreaterThan(apart.entities.count, joined.entities.count,
                             "Precondition: something actually unified.")
        for relationship in joined.relationships {
            XCTAssertFalse(relationship.evidence.isEmpty, "\(relationship.type) lost its reasons.")
        }
    }

    /// The other half of section 8: if unification does make two contributed edges into one
    /// edge, both sets of reasons have to survive. The builder merges evidence for a repeated
    /// edge, and that has to hold when the repetition is caused by resolution rather than by two
    /// analyzers agreeing.
    func testTwoEdgesThatBecomeOneKeepBothSetsOfEvidence() throws {
        let shared = object(500)
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: bundle.path))
        let main = shipped(executablePath, type: .executable, title: "Fixture")
        let library = shipped(libraryPath)
        // The same claim, made once against the shipped file and once against the object, by two
        // analyzers that do not know they are describing one thing.
        let asObject = AnatomyEntity.make(
            type: .file, title: "Shared.dylib",
            identity: AnatomyIdentity(filesystemObject: shared), source: .openFiles)
        builder.add(AnatomyFacts(
            analyzer: .bundle, entities: [main, library],
            relationships: [AnatomyRelationship(
                from: main.id, to: library.id, type: .linksTo,
                evidence: [RelationshipEvidence(.machODependency, from: .machO,
                                                detail: "A load command names it.", strength: .decisive)])]))
        builder.add(AnatomyFacts(
            analyzer: .openFiles, entities: [asObject],
            relationships: [AnatomyRelationship(
                from: main.id, to: asObject.id, type: .linksTo,
                evidence: [RelationshipEvidence(.rpathResolution, from: .machO,
                                                detail: "The @rpath spelling resolved to it.",
                                                strength: .strong)])],
            filesystemIdentities: [FilesystemIdentityObservation(
                path: libraryPath, observedAt: moment, outcome: .identified(shared))]))
        let anatomy = builder.build()

        let links = anatomy.relationships.filter { $0.type == .linksTo }
        XCTAssertEqual(links.count, 1, "One claim about one thing is one edge.")
        let edge = try XCTUnwrap(links.first)
        XCTAssertEqual(edge.evidence.count, 2, "Both reasons survive the collapse.")
        XCTAssertEqual(Set(edge.evidence.map { $0.kind.rawValue }),
                       [RelationshipEvidenceKind.machODependency.rawValue,
                        RelationshipEvidenceKind.rpathResolution.rawValue])
    }

    // MARK: Order

    /// Unification depends on the static description arriving before the runtime one, which is
    /// the order the engine assembles in and the order the builder documents. This pins what
    /// happens when it does not: the two stay separate, exactly as they did before this step.
    ///
    /// Recorded rather than engineered around. Making it order-free would mean holding
    /// observations until an entity turns up at their path, which is state the builder does not
    /// have and should not grow for a case that one production call site cannot produce. What
    /// must never happen either way is a *wrong* answer, and it cannot: an observation that finds
    /// no entity changes nothing at all.
    func testRuntimeFactsArrivingFirstFailToUnifyAndNeverMisjoin() throws {
        let shared = object(500)
        let library = shipped(libraryPath)
        let reversed = assemble(
            shipped: [library], processes: [process(101)],
            mappings: [mapping(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)], runtimeFirst: true)

        XCTAssertEqual(reversed.entities(ofType: .file).count, 1,
                       "Out of order, the two stay two — the behaviour before this step.")
        let component = try XCTUnwrap(entity(reversed, atPath: libraryPath))
        XCTAssertNil(component.identity.filesystemObject)
        let file = try XCTUnwrap(reversed.entities(ofType: .file).first)
        XCTAssertNil(file.identity.canonicalPath, "And no path was invented for the object.")
        XCTAssertEqual(file.identity.filesystemObject, shared)

        // The order the engine actually uses joins them.
        let ordered = assemble(
            shipped: [library], processes: [process(101)],
            mappings: [mapping(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])
        XCTAssertEqual(ordered.entities(ofType: .file).count, 0)
    }

    /// Given one order, the answer is the same every time. A graph built twice from one set of
    /// facts has to come out identical, or a comparison between two snapshots reports differences
    /// that are only the builder's mood.
    func testTheSameFactsBuildTheSameGraphEveryTime() {
        let shared = object(500)
        func build() -> ApplicationAnatomy {
            assemble(shipped: [shipped(libraryPath), shipped(executablePath, type: .executable)],
                     processes: [process(101), process(102, name: "Helper")],
                     mappings: [mapping(101, shared, path: libraryPath),
                                mapping(102, shared, path: libraryPath)],
                     descriptors: [descriptor(101, shared, path: libraryPath)],
                     filesystem: [libraryPath: .identified(shared)])
        }
        let first = build(), second = build()
        XCTAssertEqual(first.entities.map(\.id), second.entities.map(\.id))
        XCTAssertEqual(first.relationships.map(\.id), second.relationships.map(\.id))
    }

    // MARK: The static entity survives, and says only what it earned

    /// A component that nothing was observed holding gains nothing at all: no object, no runtime
    /// analyzer in its provenance, no runtime attribute. Static presentation must never come to
    /// imply runtime provenance because a neighbour unified.
    func testAComponentNoProcessTouchedGainsNothingFromTheReading() throws {
        let shared = object(500)
        let touched = shipped(libraryPath)
        let untouched = shipped("/Applications/Fixture.app/Contents/Frameworks/Quiet.dylib")
        let anatomy = assemble(
            shipped: [touched, untouched], processes: [process(101)],
            mappings: [mapping(101, shared, path: libraryPath)],
            filesystem: [libraryPath: .identified(shared)])

        let quiet = try XCTUnwrap(entity(anatomy, atPath: untouched.identity.canonicalPath!))
        XCTAssertNil(quiet.identity.filesystemObject)
        XCTAssertFalse(quiet.sources.contains(.openFiles),
                       "The Open File Inspector said nothing about it, so it is not among its sources.")
        XCTAssertEqual(quiet.attribute("Filesystem Object"), nil)

        let joined = try XCTUnwrap(entity(anatomy, atPath: libraryPath))
        XCTAssertTrue(joined.sources.contains(.bundle))
        XCTAssertTrue(joined.sources.contains(.openFiles),
                      "The one that was observed carries the analyzer that observed it.")
    }

    // MARK: Helpers

    private func temporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("appanatomy-unification-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
