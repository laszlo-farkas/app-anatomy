import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// The correctness properties the relationship layer has to hold, stated as concepts.
///
/// Every test here names a claim the graph must not be able to make. They are deliberately
/// written against identity and vocabulary rather than against any contributor's output: a test
/// that only checks what today's code emits proves nothing about what tomorrow's will, and each
/// of these defects arrived by way of a change that looked local.
final class RelationshipCorrectnessTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 1_700_000_000)
    private let later = Date(timeIntervalSince1970: 1_700_003_600)

    private func processEntity(pid: pid_t, startedAt: Date?, name: String = "Fixture",
                               source: AnatomyAnalyzer = .runtime) -> AnatomyEntity {
        AnatomyEntity.make(
            type: .process, title: name,
            identity: AnatomyIdentity(processIdentity: ProcessIdentity(pid: pid, startedAt: startedAt)),
            source: source)
    }

    private func fileEntity(_ object: FileObjectIdentity, name: String = "cache.db",
                            source: AnatomyAnalyzer = .openFiles) -> AnatomyEntity {
        AnatomyEntity.make(type: .file, title: name,
                           identity: AnatomyIdentity(filesystemObject: object), source: source)
    }

    // MARK: Process identity

    /// The defect: the graph identified a process by its number while the domain model had
    /// carried the start time all along. The kernel hands a number out again once its owner
    /// exits, so a number alone cannot distinguish two executions — and merging them would
    /// hand one process the other's sockets, descriptors and parentage.
    func testTwoExecutionsThatSharedANumberAreTwoEntities() {
        var resolver = AnatomyEntityResolver()
        let first = resolver.resolve(processEntity(pid: 123, startedAt: earlier, name: "Fixture"))
        let second = resolver.resolve(processEntity(pid: 123, startedAt: later, name: "Impostor"))
        XCTAssertNotEqual(first, second, "A reused PID is not a surviving process.")
        XCTAssertEqual(resolver.count, 2)
    }

    /// Relationships must not pool either. Merging is how evidence leaks between two things
    /// that were never the same thing.
    func testARelationshipDoesNotLeakBetweenTwoExecutionsThatSharedANumber() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let old = processEntity(pid: 123, startedAt: earlier, name: "Fixture")
        let new = processEntity(pid: 123, startedAt: later, name: "Fixture")
        let socket = AnatomyEntity.make(type: .networkEndpoint, title: "93.184.216.34:443",
                                        identity: AnatomyIdentity(identifier: "93.184.216.34:443"),
                                        source: .network)
        builder.add(AnatomyFacts(analyzer: .runtime, entities: [old, new, socket], relationships: [
            AnatomyRelationship(from: old.id, to: socket.id, type: .connectsTo,
                                evidence: [RelationshipEvidence(.socketOwnership, from: .network,
                                                               detail: "The earlier execution held it.",
                                                               strength: .decisive)],
                                observation: RelationshipObservation(at: earlier)),
        ]))
        let anatomy = builder.build()
        XCTAssertEqual(anatomy.entities(ofType: .process).count, 2)
        XCTAssertEqual(anatomy.outgoing(from: old.id).count, 1)
        XCTAssertTrue(anatomy.outgoing(from: new.id).isEmpty,
                      "The later execution never held that socket; nothing may give it one.")
    }

    /// The other direction, which is the whole reason identity exists: two inspectors that
    /// describe the same execution must land on one entity.
    func testOneExecutionDescribedByTwoContributorsIsOneEntity() {
        var resolver = AnatomyEntityResolver()
        var fromRuntime = processEntity(pid: 4217, startedAt: earlier, source: .runtime)
        fromRuntime.add("Classification", "Main", from: .runtime)
        var fromFiles = processEntity(pid: 4217, startedAt: earlier, source: .openFiles)
        fromFiles.add("Descriptors", "12", from: .openFiles)

        let id = resolver.resolve(fromRuntime)
        XCTAssertEqual(resolver.resolve(fromFiles), id)
        XCTAssertEqual(resolver.count, 1)
        let merged = resolver.entity(id)
        XCTAssertEqual(merged?.sources, [.runtime, .openFiles])
        XCTAssertEqual(merged?.attribute("Descriptors"), "12")
        XCTAssertEqual(resolver.resolutions.last?.basis, .processIdentity)
    }

    /// The number is still shown. It is how a person finds the process in Activity Monitor;
    /// it simply stopped being what the graph believes the process *is*.
    func testTheProcessNumberIsStillAvailableForDisplay() {
        let entity = processEntity(pid: 4217, startedAt: earlier)
        XCTAssertEqual(entity.identity.processIdentity?.pid, 4217)
        XCTAssertEqual(entity.identity.processIdentity?.isStable, true)
    }

    /// An identity whose start time could not be read says so. It is still usable — a PID is
    /// unique among living processes, which is all one sample needs — but it must not pretend
    /// to the stability the full identity has.
    func testAnIdentityWithoutAStartTimeAdmitsItIsNotStable() {
        let unstable = ProcessIdentity(pid: 123, startedAt: nil)
        XCTAssertFalse(unstable.isStable)
        XCTAssertTrue(unstable.token.hasSuffix("@unknown"),
                      "The key has to carry the admission, or it silently reads as an identity.")
        XCTAssertNotEqual(unstable.token, ProcessIdentity(pid: 123, startedAt: earlier).token)
    }

    // MARK: Filesystem object identity

    func testOneFilesystemObjectSeenTwiceIsOneEntity() {
        var resolver = AnatomyEntityResolver()
        let object = FileObjectIdentity(deviceID: 7, inode: 55)
        let id = resolver.resolve(fileEntity(object, name: "cache.db", source: .openFiles))
        XCTAssertEqual(resolver.resolve(fileEntity(object, name: "cache.db", source: .runtime)), id)
        XCTAssertEqual(resolver.count, 1)
        XCTAssertEqual(resolver.resolutions.last?.basis, .filesystemObject)
    }

    /// The defect this replaced: the dev:inode was packed into `identifier`, the same slot a
    /// group name, a team and a host:port live in. Nothing but the entity type kept them
    /// apart, and an entity type is a classification rather than a guarantee.
    func testAStringThatLooksLikeAFilesystemObjectIsNotOne() {
        var resolver = AnatomyEntityResolver()
        let file = fileEntity(FileObjectIdentity(deviceID: 7, inode: 55))
        let lookalike = AnatomyEntity.make(type: .file, title: "7:55",
                                           identity: AnatomyIdentity(identifier: "7:55"),
                                           source: .bundle)
        XCTAssertNotEqual(resolver.resolve(file), resolver.resolve(lookalike),
                          "Identity is the kernel's numbers, not text that renders the same way.")
        XCTAssertEqual(resolver.count, 2)
    }

    /// A path is a name. Two objects reported at one path — which is what a file replaced
    /// mid-inspection looks like — are two objects, and the path must not merge them.
    func testOnePathReportingTwoObjectsStaysTwoEntities() {
        var resolver = AnatomyEntityResolver()
        var first = fileEntity(FileObjectIdentity(deviceID: 1, inode: 100), name: "config.json")
        first.add("Path", "/tmp/config.json", from: .openFiles)
        var second = fileEntity(FileObjectIdentity(deviceID: 1, inode: 101), name: "config.json")
        second.add("Path", "/tmp/config.json", from: .openFiles)
        XCTAssertNotEqual(resolver.resolve(first), resolver.resolve(second))
        XCTAssertEqual(resolver.count, 2)
    }

    /// The identity is typed; the rendering of it is an attribute. That direction is fine and
    /// unavoidable. The reverse — deriving identity from the rendering — is what was wrong.
    func testTheFilesystemIdentityIsNotParsedBackOutOfAString() {
        let entity = fileEntity(FileObjectIdentity(deviceID: 7, inode: 55))
        XCTAssertEqual(entity.identity.filesystemObject, FileObjectIdentity(deviceID: 7, inode: 55))
        XCTAssertNil(entity.identity.identifier,
                     "Nothing should be tempted to compare this with a group name.")
    }

    // MARK: Observation, not history and not liveness

    /// The defect: `isActive` was `true` at every construction site, was never extended, was
    /// never set to `false` by anything, and was exported. A consumer read a liveness claim
    /// backed by nothing. There is no mechanism in a one-shot sample that could support one,
    /// so the concept is gone rather than computed.
    func testARelationshipCannotClaimItIsStillActive() {
        let observation = RelationshipObservation(at: earlier)
        let fields = Mirror(reflecting: observation).children.compactMap(\.label)
        XCTAssertEqual(Set(fields), ["observedAt", "heldSince"],
                       "Anything else here is a claim about now, which one sample cannot make.")
    }

    /// Stated at the vocabulary level too, so re-adding the field fails a test rather than a
    /// review. A sampled edge knows when it was read and nothing more.
    func testAnExportedRelationshipCarriesNoLivenessField() throws {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: "/tmp/Fixture.app"))
        let process = processEntity(pid: 4217, startedAt: earlier)
        let file = fileEntity(FileObjectIdentity(deviceID: 7, inode: 55))
        builder.add(AnatomyFacts(analyzer: .openFiles, entities: [process, file], relationships: [
            AnatomyRelationship(from: process.id, to: file.id, type: .opens,
                                evidence: [RelationshipEvidence(.openDescriptor, from: .openFiles,
                                                               detail: "Descriptor 5 was held on it.",
                                                               strength: .decisive)],
                                observation: RelationshipObservation(at: later)),
        ]))
        let json = ApplicationAnatomyExport.json(builder.build())
        XCTAssertFalse(json.contains("\"isActive\""))
        XCTAssertFalse(json.contains("\"firstSeen\""), "It meant two things and is gone.")
        XCTAssertFalse(json.contains("\"lastSeen\""), "There was only ever one reading.")
        XCTAssertTrue(json.contains("\"observedAt\""))
    }

    /// One sample is not a history. `observedAt` is a moment that was read, not the start of a
    /// span anything watched.
    func testASampledRelationshipRecordsOneMomentAndNoSpan() {
        let sampled = RelationshipObservation(at: later)
        XCTAssertEqual(sampled.observedAt, later)
        XCTAssertNil(sampled.heldSince,
                     "Nothing read says when the descriptor was opened, so nothing may say it.")
    }

    /// The other half of the split. A process has run the image it was launched from since the
    /// kernel created it — that is a derivation the system supports, and it is a different
    /// claim from "this was observed then", so it gets a different field.
    func testADerivedRelationshipKeepsItsStartApartFromTheReading() {
        let derived = RelationshipObservation(at: later, heldSince: earlier)
        XCTAssertEqual(derived.observedAt, later, "The reading happened when the reading happened.")
        XCTAssertEqual(derived.heldSince, earlier)
        XCTAssertNotEqual(derived.observedAt, derived.heldSince,
                          "One timestamp meaning both is the defect this split exists to stop.")
    }

    /// Merging two sightings moves the reading forward and the derivation back. It must never
    /// invent a span between two unrelated readings.
    func testMergingTwoSightingsKeepsTheReadingAndTheDerivationApart() {
        var observation = RelationshipObservation(at: earlier)
        observation.absorb(RelationshipObservation(at: later, heldSince: earlier))
        XCTAssertEqual(observation.observedAt, later)
        XCTAssertEqual(observation.heldSince, earlier)

        var sampled = RelationshipObservation(at: earlier)
        sampled.absorb(RelationshipObservation(at: later))
        XCTAssertNil(sampled.heldSince, "Two readings are two readings, not a period of validity.")
    }

    /// Static structure is not observed at a moment. A bundle contains what it contains, and
    /// attaching a timestamp to that would invite the reader to wonder what changed since.
    func testStaticStructureCarriesNoObservationTime() {
        let relationship = AnatomyRelationship(
            from: "a", to: "b", type: .contains,
            evidence: [RelationshipEvidence(.physicalContainment, from: .bundle,
                                            detail: "It is inside the bundle.", strength: .decisive)])
        XCTAssertNil(relationship.observation)
        XCTAssertFalse(relationship.type.isRuntime)
    }
}
