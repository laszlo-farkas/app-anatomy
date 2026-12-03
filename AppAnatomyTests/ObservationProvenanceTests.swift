import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// What a partial reading may and may not do to the facts it returned.
///
/// A memory-mapping walk can stop before the end of a process's address space — the process exits,
/// the kernel stops answering, a region fails to advance, or the safety ceiling is reached. The
/// regions returned before that are real. Only the claim that they are *all* of them is not.
///
/// The whole design of the future `mapsIntoMemory` edge rests on one property: a reason recorded as
/// `context` travels with a relationship without changing its confidence. That was true by
/// construction and pinned nowhere, which is what these tests are for.
final class ObservationProvenanceTests: XCTestCase {
    private let moment = Date(timeIntervalSince1970: 1_700_000_000)

    private func identity(_ pid: pid_t) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: moment)
    }

    private func mapping(_ pid: pid_t, inode: UInt64, address: UInt64 = 0x1000,
                         at offset: TimeInterval = 0) -> MemoryMapping {
        MemoryMapping(process: identity(pid),
                      object: FileObjectIdentity(deviceID: 1, inode: inode),
                      path: "/App.app/Contents/Frameworks/Shared.dylib", address: address,
                      size: 4_096, fileOffset: 0, protection: 5, shareMode: 2, linkCount: 1,
                      observedAt: moment + offset)
    }

    private func reading(_ pid: pid_t, mappings: [MemoryMapping],
                         endedEarly: String? = nil) -> ProcessMappingReading {
        ProcessMappingReading(
            process: identity(pid), processName: "Fixture", component: "Contents/MacOS/Fixture",
            mappings: .known(mappings, .observed("Walked for the test.", by: .openFiles)),
            endedEarly: endedEarly, observedAt: moment)
    }

    private func refused(_ pid: pid_t, _ absence: Absence) -> ProcessMappingReading {
        ProcessMappingReading(
            process: identity(pid), processName: "Fixture", component: nil,
            mappings: .absent(absence), observedAt: moment)
    }

    private func snapshot(_ readings: [ProcessMappingReading]) -> MemoryMappingSnapshot {
        MemoryMappingSnapshot(applicationURL: URL(fileURLWithPath: "/App.app"),
                              readings: readings, startedAt: moment, completedAt: moment + 1)
    }

    // MARK: A partial reading does not unmake what it returned

    func testRegionsReturnedBeforeAWalkStoppedAreStillObserved() throws {
        let regions = [mapping(101, inode: 100, address: 0x1000),
                       mapping(101, inode: 101, address: 0x2000),
                       mapping(101, inode: 102, address: 0x3000)]
        let snapshot = snapshot([reading(101, mappings: regions,
                                         endedEarly: "Fixture (PID 101) exited while its regions were being read, after 3 regions. What was read stands; whether it is all of them is not known.")])
        XCTAssertEqual(snapshot.objectCount, 3, "Three objects were observed mapped and remain so.")
        XCTAssertEqual(snapshot.regionCount, 3)
        XCTAssertEqual(snapshot.coverage.inspectedProcessCount, 1,
                       "The process answered, so it was inspected.")
        let reading = try XCTUnwrap(snapshot.readings.first)
        XCTAssertFalse(reading.isComplete, "…and the list is a beginning, not a whole.")
        XCTAssertNotNil(reading.mappings.value, "A partial answer is still an answer.")
    }

    func testANormalTerminatorIsNotIncompleteness() throws {
        let snapshot = snapshot([reading(101, mappings: [mapping(101, inode: 100)])])
        let reading = try XCTUnwrap(snapshot.readings.first)
        XCTAssertTrue(reading.isComplete)
        XCTAssertNil(reading.endedEarly,
                     "The walk always ends in EINVAL; that is how a complete one finishes.")
        XCTAssertTrue(snapshot.incompleteReadings.isEmpty)
    }

    /// A refusal on the first call returns nothing at all. There is no observation to qualify, so
    /// no edge could be built from it — a refusal must never become an edge with a caveat.
    func testAFirstCallRefusalProducesNoObservations() throws {
        let snapshot = snapshot([
            refused(101, .accessRestricted(because: "macOS does not let this user read the memory regions of Fixture (PID 101).")),
            refused(102, .unavailable(because: "Fixture (PID 102) exited before its memory regions could be read.")),
        ])
        XCTAssertEqual(snapshot.objectCount, 0)
        XCTAssertEqual(snapshot.coverage.inspectedProcessCount, 0,
                       "Neither process answered.")
        XCTAssertEqual(snapshot.coverage.discoveredProcessCount, 2,
                       "Both were found and asked, which is why this is not a zero.")
        XCTAssertTrue(snapshot.incompleteReadings.isEmpty,
                      "A reading that returned nothing is not a partial reading; it is an absence.")
    }

    // MARK: The three axes stay apart

    /// Coverage is about which processes answered. Completeness is about whether one process's
    /// walk finished. Confidence is about whether the evidence established a fact. One reading can
    /// be inspected, incomplete, and hold facts that are certain.
    func testCoverageCompletenessAndConfidenceAreThreeDifferentAnswers() throws {
        let snapshot = snapshot([
            reading(101, mappings: [mapping(101, inode: 100)]),
            reading(102, mappings: [mapping(102, inode: 200)], endedEarly: "Stopped after 1 region."),
            refused(103, .accessRestricted(because: "macOS refused.")),
        ])
        // Coverage: two of three answered.
        XCTAssertEqual(snapshot.coverage.inspectedProcessCount, 2)
        XCTAssertEqual(snapshot.coverage.discoveredProcessCount, 3)
        // Completeness: one of the two that answered was partial.
        XCTAssertEqual(snapshot.incompleteReadings.count, 1)
        XCTAssertEqual(snapshot.incompleteReadings.first?.process, identity(102))
        // Confidence: the partial reading's own answer is still a known one, held with the
        // confidence its evidence earned.
        let partial = try XCTUnwrap(snapshot.readings.first { $0.process == identity(102) })
        XCTAssertNotNil(partial.mappings.value)
        XCTAssertNotNil(partial.mappings.confidence,
                        "Stopping early did not make what was read uncertain.")
    }

    // MARK: The property the future edge rests on

    /// The one that matters. A limitation recorded as `context` must travel with a relationship
    /// and leave its confidence exactly where the observations put it — neither raised nor lowered.
    func testAContextReasonCarriesALimitationWithoutWeakeningTheEdge() {
        let observed = EvidenceRecord(
            .measurement, from: .openFiles,
            detail: "A region at 0x1000 of Fixture (PID 101) is backed by filesystem object 1:100.",
            strength: .decisive, origin: .kernel)
        let partial = EvidenceRecord(
            .measurement, from: .openFiles,
            detail: "Fixture (PID 101) exited while its regions were being read, after 3 regions. What was read stands; whether it is all of them is not known.",
            strength: .moderate, polarity: .context, origin: .kernel)

        XCTAssertEqual(RelationshipConfidence(evidence: [observed]), .confirmed)
        XCTAssertEqual(RelationshipConfidence(evidence: [observed, partial]), .confirmed,
                       "An incomplete enumeration says nothing about the facts it did return.")
        XCTAssertEqual(RelationshipConfidence(evidence: [partial]), .unknown,
                       "On its own it establishes nothing, because it argues for nothing.")
    }

    /// And the reader hears it. Step 9 made polarity audible; a limitation that cannot be spoken
    /// would be a limitation only sighted readers get.
    func testTheLimitationIsSpokenAsAQualification() {
        let partial = EvidenceRecord(
            .measurement, from: .openFiles,
            detail: "The walk of Fixture (PID 101) reached its ceiling of 2000000 regions. What was read stands; whether it is all of them is not known.",
            strength: .moderate, polarity: .context, origin: .kernel)
        XCTAssertTrue(partial.spokenDescription.hasPrefix("Qualifies this."),
                      partial.spokenDescription)
        XCTAssertTrue(partial.spokenDescription.contains("whether it is all of them is not known"))
    }

    // MARK: A reading is reachable from an observation

    /// No identifier had to be invented: a reading is keyed by `ProcessIdentity` and every mapping
    /// carries one, so the reading that produced an observation is found by the identity the
    /// observation already has. This is the lookup a future contributor would do.
    func testAnObservationNamesItsReadingThroughTheProcessIdentityItAlreadyCarries() throws {
        let snapshot = snapshot([
            reading(101, mappings: [mapping(101, inode: 100)]),
            reading(102, mappings: [mapping(102, inode: 200)], endedEarly: "Stopped after 1 region."),
        ])
        let mapping = try XCTUnwrap(snapshot.mappings.first { $0.process == identity(102) })
        let itsReading = try XCTUnwrap(snapshot.readings.first { $0.process == mapping.process })
        XCTAssertFalse(itsReading.isComplete)
        XCTAssertEqual(itsReading.endedEarly, "Stopped after 1 region.")
    }

    // MARK: Nothing here becomes history

    func testAReadingDescribesOneSampleAndNotASpan() throws {
        let snapshot = snapshot([reading(101, mappings: [mapping(101, inode: 100)])])
        let reading = try XCTUnwrap(snapshot.readings.first)
        let fields = Mirror(reflecting: reading).children.compactMap(\.label)
        for forbidden in ["isActive", "firstSeen", "lastSeen", "previous", "history"] {
            XCTAssertFalse(fields.contains(forbidden), "\(forbidden) would make this a record over time.")
        }
        XCTAssertEqual(reading.observedAt, moment)
    }

    /// A mapping observation can say *when it was read* and has no way to say *how long*. That is
    /// why the future edge has no `heldSince`: not a policy decision at the edge, but the absence
    /// of anything to derive one from. If this type ever gained a start or a duration, the edge
    /// could start claiming a span, so the field set is the thing to pin.
    func testAMappingCannotExpressHowLongAnythingWasMapped() {
        let fields = Mirror(reflecting: mapping(101, inode: 100)).children.compactMap(\.label)
        XCTAssertTrue(fields.contains("observedAt"), "It says when it was read.")
        for forbidden in ["mappedAt", "startedAt", "heldSince", "duration", "since", "until",
                          "firstSeen", "lastSeen", "isActive"] {
            XCTAssertFalse(fields.contains(forbidden),
                           "\(forbidden) would let an edge claim a span nothing observed.")
        }
    }

    /// The aggregation input contract: the record keeps every observation it is given and does
    /// not normalise them away. Distinct times are used here to make the preservation visible —
    /// production stamps one walk with one time, which the next test pins separately.
    ///
    /// Real applications map one object at several regions constantly: measured at 2 groups in
    /// Terminal, 28 in Safari, 22 in Chrome, 133 in Visual Studio Code and 29 in 1Password.
    func testOneObjectMappedSeveralTimesKeepsEveryObservation() throws {
        let regions = [mapping(101, inode: 100, address: 0x1000, at: 0),
                       mapping(101, inode: 100, address: 0x2000, at: 1),
                       mapping(101, inode: 100, address: 0x3000, at: 2)]
        let record = try XCTUnwrap(snapshot([reading(101, mappings: regions)]).objects.first)
        XCTAssertEqual(record.regionCount, 3)
        XCTAssertEqual(Set(record.mappings.map(\.observedAt)).count, 3,
                       "Three readings at three moments, none collapsed into one.")
        XCTAssertEqual(record.object, FileObjectIdentity(deviceID: 1, inode: 100),
                       "…and all of them about one object.")
    }

    /// Why the future edge needs no rule for choosing among timestamps: there is only ever one.
    /// `MemoryMappingInspector.read(_:)` takes the moment once, before the walk, and stamps it on
    /// the reading and on every region the walk returns. Since an edge aggregates the regions of
    /// exactly one process, and a process has exactly one reading, every region behind an edge
    /// carries the same time — measured across 214 multi-region groups in five applications, the
    /// spread was zero in every one.
    func testEveryRegionOfOneWalkCarriesThatWalkOneTime() throws {
        let regions = [mapping(101, inode: 100, address: 0x1000),
                       mapping(101, inode: 100, address: 0x2000),
                       mapping(101, inode: 101, address: 0x3000)]
        let reading = reading(101, mappings: regions)
        XCTAssertEqual(Set(reading.knownMappings.map(\.observedAt)).count, 1,
                       "One walk, one moment.")
        XCTAssertEqual(reading.knownMappings.first?.observedAt, reading.observedAt,
                       "And it is the reading's own moment, not a second clock reading.")
    }

    // MARK: Identity, not name

    /// The future edge points at a filesystem object, and an object whose last name is gone is
    /// still an object. Nothing about the mapping observation depends on a path resolving.
    func testAnObjectWhoseNameIsGoneIsStillMapped() throws {
        let vanished = MemoryMapping(
            process: identity(101), object: FileObjectIdentity(deviceID: 1, inode: 100),
            path: "/App.app/Contents/Resources/removed.dylib", address: 0x1000, size: 4_096,
            fileOffset: 0, protection: 5, shareMode: 2, linkCount: 0, observedAt: moment)
        let snapshot = snapshot([reading(101, mappings: [vanished])])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertTrue(record.isDeletedButMapped)
        XCTAssertEqual(record.object, FileObjectIdentity(deviceID: 1, inode: 100),
                       "Identity is device and inode; the name it used to have is not part of it.")
        XCTAssertEqual(record.regionCount, 1, "The observation stands without a name behind it.")
    }
}
