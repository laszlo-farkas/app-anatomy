import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// The Open Files reading's claim about bundle membership, after it stopped being made from a path.
///
/// The defect this pins was real and shipping. `FileRelationship.insideApplicationBundle`
/// documented itself as meaning "the file is part of what the application ships", and it was
/// decided by nothing but a path prefix. Measured on this Mac, Google Chrome was executing
/// filesystem object 16777233:163669220 while the path
/// `/Applications/Google Chrome.app/Contents/MacOS/Google Chrome` had come to name
/// 16777233:167931870. The pane called the running object part of the bundle. It was not.
///
/// These tests are the deterministic version of that, so correctness does not depend on Chrome
/// remaining in that state.
final class OpenFileBundleCorrespondenceTests: XCTestCase {
    private let bundle = URL(fileURLWithPath: "/Applications/Fixture.app")
    private let insideBundle = "/Applications/Fixture.app/Contents/MacOS/Fixture"
    private let outsideBundle = "/Users/someone/Library/Caches/Fixture/cache.db"

    private func identity(_ pid: pid_t) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: 1_000))
    }

    private func object(_ device: UInt32, _ inode: UInt64) -> FileObjectIdentity {
        FileObjectIdentity(deviceID: device, inode: inode)
    }

    private func descriptor(_ path: String, _ object: FileObjectIdentity,
                            fd: Int32 = 3, links: UInt16 = 1) -> OpenFileDescriptor {
        OpenFileDescriptor(
            process: identity(101), descriptor: fd, path: path, isPathComplete: true,
            kind: .regularFile, object: object, linkCount: links, sizeBytes: 2_048,
            access: .absent(.unknown(because: "Not the subject of this test.")),
            observedAt: Date(timeIntervalSince1970: 2_000))
    }

    private func mapping(_ path: String, _ object: FileObjectIdentity,
                         links: UInt16 = 1) -> MemoryMapping {
        MemoryMapping(process: identity(101), object: object, path: path, address: 0x1000,
                      size: 4_096, fileOffset: 0, protection: 5, shareMode: 2, linkCount: links,
                      observedAt: Date(timeIntervalSince1970: 2_000))
    }

    private func resolver(_ table: [String: FilesystemIdentityObservation.Outcome])
        -> FilesystemIdentityResolver {
        { path in table[path] ?? .nameResolvedToNothing }
    }

    private func descriptorSnapshot(_ descriptors: [OpenFileDescriptor],
                                    _ table: [String: FilesystemIdentityObservation.Outcome])
        -> OpenFileSnapshot {
        OpenFileSnapshot(
            applicationURL: bundle,
            readings: [ProcessFileReading(
                process: identity(101), processName: "Fixture", component: "Contents/MacOS/Fixture",
                descriptors: .known(descriptors, .observed("Read for the test.", by: .openFiles)),
                listedDescriptorCount: descriptors.count, socketDescriptorCount: 0,
                observedAt: Date(timeIntervalSince1970: 2_000))],
            startedAt: Date(timeIntervalSince1970: 2_000),
            completedAt: Date(timeIntervalSince1970: 2_001),
            resolver: resolver(table))
    }

    private func mappingSnapshot(_ mappings: [MemoryMapping],
                                 _ table: [String: FilesystemIdentityObservation.Outcome])
        -> MemoryMappingSnapshot {
        MemoryMappingSnapshot(
            applicationURL: bundle,
            readings: [ProcessMappingReading(
                process: identity(101), processName: "Fixture", component: "Contents/MacOS/Fixture",
                mappings: .known(mappings, .observed("Read for the test.", by: .openFiles)),
                observedAt: Date(timeIntervalSince1970: 2_000))],
            startedAt: Date(timeIntervalSince1970: 2_000),
            completedAt: Date(timeIntervalSince1970: 2_001),
            resolver: resolver(table))
    }

    // MARK: The claim is identity-backed

    func testAnObjectTheBundleNameLeadsToIsConfirmed() throws {
        let shipped = object(1, 100)
        let snapshot = descriptorSnapshot([descriptor(insideBundle, shipped)],
                                          [insideBundle: .identified(shipped)])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertEqual(record.bundleCorrespondence?.isSameObject, true)
        XCTAssertNil(record.bundleCorrespondence?.badge,
                     "The ordinary case is not worth interrupting a reader about.")
    }

    /// The Chrome bug, deterministically.
    func testAnObjectInsideTheBundleWhoseIdentityDiffersIsNotConfirmed() throws {
        let stillRunning = object(1, 163_669_220)
        let onDiskNow = object(1, 167_931_870)
        let snapshot = descriptorSnapshot([descriptor(insideBundle, stillRunning)],
                                          [insideBundle: .identified(onDiskNow)])
        let record = try XCTUnwrap(snapshot.objects.first)

        XCTAssertEqual(record.observedPaths.first?.relationship, .insideApplicationBundle,
                       "Where the name is remains true and is still shown.")
        XCTAssertEqual(record.bundleCorrespondence?.isSameObject, false,
                       "But the object is not the one that name leads to.")
        XCTAssertEqual(record.bundleCorrespondence?.namesADifferentObject, true)
        XCTAssertEqual(record.bundleCorrespondence?.badge, "Name leads elsewhere")
    }

    func testTheDeviceParticipatesEvenWhenTheInodeMatches() throws {
        let held = object(16_777_234, 368_308)
        let named = object(16_777_233, 368_308)
        let snapshot = descriptorSnapshot([descriptor(insideBundle, held)],
                                          [insideBundle: .identified(named)])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertEqual(record.bundleCorrespondence?.namesADifferentObject, true)
    }

    // MARK: Silence stays silence

    func testANameThatLeadsNowhereDoesNotBecomeOutsideTheBundle() throws {
        let held = object(1, 100)
        let snapshot = descriptorSnapshot([descriptor(insideBundle, held, links: 0)], [:])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertEqual(record.bundleCorrespondence, .noObjectAtPath)
        XCTAssertEqual(record.bundleCorrespondence?.namesADifferentObject, false)
        XCTAssertEqual(record.observedPaths.first?.relationship, .insideApplicationBundle,
                       "The name the kernel remembers is still where it is; nothing moved it out.")
    }

    func testADeniedNameDoesNotBecomeOutsideTheBundle() throws {
        let held = object(1, 100)
        let snapshot = descriptorSnapshot(
            [descriptor(insideBundle, held)],
            [insideBundle: .notEstablished(.accessRestricted(because: "macOS refused."))])
        let record = try XCTUnwrap(snapshot.objects.first)
        guard case let .notEstablished(absence) = try XCTUnwrap(record.bundleCorrespondence) else {
            return XCTFail("A denial is not a denial of the object.")
        }
        XCTAssertEqual(absence.reason, .accessRestricted)
        XCTAssertNil(record.bundleCorrespondence?.badge)
    }

    /// Deletion semantics are the reading's own and are not touched by this.
    func testDeletedButOpenKeepsItsDeletionSemantics() throws {
        let held = object(1, 100)
        let snapshot = descriptorSnapshot([descriptor(insideBundle, held, links: 0)], [:])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertTrue(record.isDeletedButOpen)
        XCTAssertEqual(record.bundleCorrespondence, .noObjectAtPath)
    }

    func testDeletedButMappedKeepsItsDeletionSemantics() throws {
        let held = object(1, 100)
        let snapshot = mappingSnapshot([mapping(insideBundle, held, links: 0)], [:])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertTrue(record.isDeletedButMapped)
        XCTAssertEqual(record.bundleCorrespondence, .noObjectAtPath)
    }

    // MARK: One classifier, two readings

    /// Both readings must answer identically for one object, or the pane contradicts itself when
    /// a reader switches between them.
    func testDescriptorAndMappingReadingsAgreeAboutOneObject() throws {
        let stillRunning = object(1, 163_669_220)
        let onDiskNow = object(1, 167_931_870)
        let table: [String: FilesystemIdentityObservation.Outcome] = [insideBundle: .identified(onDiskNow)]

        let fromDescriptors = try XCTUnwrap(
            descriptorSnapshot([descriptor(insideBundle, stillRunning)], table).objects.first)
        let fromMappings = try XCTUnwrap(
            mappingSnapshot([mapping(insideBundle, stillRunning)], table).objects.first)

        // Compared by what they conclude, not by when each reading happened. The two readings
        // ask the filesystem separately and therefore carry their own moments — which is the
        // honest behaviour, and is asserted as such below rather than papered over.
        XCTAssertEqual(fromDescriptors.bundleCorrespondence?.namesADifferentObject,
                       fromMappings.bundleCorrespondence?.namesADifferentObject,
                       "Which kernel interface saw the object is not part of what the object is.")
        XCTAssertEqual(fromDescriptors.bundleCorrespondence?.explanation,
                       fromMappings.bundleCorrespondence?.explanation)
        XCTAssertEqual(fromDescriptors.bundleCorrespondence?.badge,
                       fromMappings.bundleCorrespondence?.badge)
        XCTAssertEqual(fromMappings.bundleCorrespondence?.badge, "Name leads elsewhere")
    }

    func testBothReadingsConfirmTheSameObjectTheSameWay() throws {
        let shipped = object(1, 100)
        let table: [String: FilesystemIdentityObservation.Outcome] = [insideBundle: .identified(shipped)]
        let fromDescriptors = try XCTUnwrap(
            descriptorSnapshot([descriptor(insideBundle, shipped)], table).objects.first)
        let fromMappings = try XCTUnwrap(
            mappingSnapshot([mapping(insideBundle, shipped)], table).objects.first)
        XCTAssertEqual(fromDescriptors.bundleCorrespondence?.isSameObject, true)
        XCTAssertEqual(fromMappings.bundleCorrespondence?.isSameObject, true)
        XCTAssertEqual(fromDescriptors.bundleCorrespondence?.explanation,
                       fromMappings.bundleCorrespondence?.explanation)
    }

    // MARK: The observation surface

    func testAnObjectOutsideTheBundleIsNeverAskedAbout() throws {
        let cached = object(2, 7)
        let snapshot = descriptorSnapshot([descriptor(outsideBundle, cached)],
                                          [outsideBundle: .identified(object(2, 999))])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertNil(record.bundleNameObservation,
                     "Its classification is a location claim, which is true as stated.")
        XCTAssertNil(record.bundleCorrespondence)
        XCTAssertNotEqual(record.observedPaths.first?.relationship, .insideApplicationBundle)
    }

    /// The syscalls happen once, while the snapshot is built — which is inspection work, not view
    /// work. Counting them proves the surface is the narrow one and that nothing re-asks.
    func testTheFilesystemIsAskedOncePerObjectInsideTheBundleAndNotAgain() throws {
        let shipped = object(1, 100)
        let cached = object(2, 7)
        let counter = Counter()
        let snapshot = OpenFileSnapshot(
            applicationURL: bundle,
            readings: [ProcessFileReading(
                process: identity(101), processName: "Fixture", component: "Contents/MacOS/Fixture",
                descriptors: .known([descriptor(insideBundle, shipped, fd: 3),
                                     descriptor(insideBundle, shipped, fd: 4),
                                     descriptor(outsideBundle, cached, fd: 5)],
                                    .observed("Read for the test.", by: .openFiles)),
                listedDescriptorCount: 3, socketDescriptorCount: 0,
                observedAt: Date(timeIntervalSince1970: 2_000))],
            startedAt: Date(timeIntervalSince1970: 2_000),
            completedAt: Date(timeIntervalSince1970: 2_001),
            resolver: { path in counter.record(path); return .identified(shipped) })

        XCTAssertEqual(counter.paths, [insideBundle],
                       "One object inside the bundle, two descriptors on it, one question asked.")

        // Reading the answer as many times as a view would never asks again.
        let record = try XCTUnwrap(snapshot.objects.first { $0.object == shipped })
        for _ in 0..<10 { _ = record.bundleCorrespondence }
        _ = snapshot.objects.map(\.bundleCorrespondence)
        XCTAssertEqual(counter.paths, [insideBundle], "Rendering must not touch the filesystem.")
    }

    /// A fresh snapshot is a fresh observation: nothing is carried across refreshes, so a name
    /// that has come to lead somewhere else is noticed the next time the reading runs.
    func testEachReadingObservesTheNameAgain() throws {
        let held = object(1, 100)
        let counter = Counter()
        func take(_ outcome: FilesystemIdentityObservation.Outcome) -> OpenFileSnapshot {
            OpenFileSnapshot(
                applicationURL: bundle,
                readings: [ProcessFileReading(
                    process: identity(101), processName: "Fixture", component: "Contents/MacOS/Fixture",
                    descriptors: .known([descriptor(insideBundle, held)],
                                        .observed("Read for the test.", by: .openFiles)),
                    listedDescriptorCount: 1, socketDescriptorCount: 0,
                    observedAt: Date(timeIntervalSince1970: 2_000))],
                startedAt: Date(timeIntervalSince1970: 2_000),
                completedAt: Date(timeIntervalSince1970: 2_001),
                resolver: { path in counter.record(path); return outcome })
        }
        let first = try XCTUnwrap(take(.identified(held)).objects.first)
        XCTAssertEqual(first.bundleCorrespondence?.isSameObject, true)

        let second = try XCTUnwrap(take(.identified(object(1, 101))).objects.first)
        XCTAssertEqual(second.bundleCorrespondence?.namesADifferentObject, true,
                       "The second reading asked again and got a different answer.")
        XCTAssertEqual(counter.paths.count, 2, "Once per reading, never cached between them.")
    }

    // MARK: Grouping, counts and wording

    /// Location grouping is unchanged: it was always a claim about where a name is, and that
    /// claim was never the false one. What changed is what the group's explanation promises.
    func testGroupingStillFollowsLocationAndCountsAreUnchanged() {
        let stillRunning = object(1, 163_669_220)
        let snapshot = descriptorSnapshot([descriptor(insideBundle, stillRunning)],
                                          [insideBundle: .identified(object(1, 167_931_870))])
        let model = OpenFilesPresentation(snapshot: snapshot, hasSampled: true)
        let group = model.groups.first { $0.relationship == .insideApplicationBundle }
        XCTAssertEqual(group?.count, 1,
                       "The object is still listed where its name is; it is not hidden or moved.")
    }

    func testTheBundleLocationNoLongerClaimsTheObjectIsShipped() {
        let explanation = FileRelationship.insideApplicationBundle.explanation.lowercased()
        XCTAssertFalse(explanation.contains("part of what it ships"),
                       "That inference from a path prefix is the defect this step removed.")
        XCTAssertTrue(explanation.contains("where the name is"),
                      "It says what it is: a location.")
    }

    func testTheDivergenceIsAnnouncedToAssistiveTechnology() {
        let stillRunning = object(1, 163_669_220)
        let snapshot = descriptorSnapshot([descriptor(insideBundle, stillRunning)],
                                          [insideBundle: .identified(object(1, 167_931_870))])
        let model = OpenFilesPresentation(snapshot: snapshot, hasSampled: true)
        let label = model.accessibilityLabel(for: snapshot.objects[0])
        XCTAssertTrue(label.contains("leads to a different filesystem object"), label)
        for word in ["read", "wrote", "loaded", "depends", "owns", "outdated", "stale"] {
            XCTAssertFalse(label.lowercased().contains(word), "\"\(word)\" in: \(label)")
        }
    }

    func testTheMappingReadingAnnouncesTheDivergenceToo() {
        let stillRunning = object(1, 163_669_220)
        let snapshot = mappingSnapshot([mapping(insideBundle, stillRunning)],
                                       [insideBundle: .identified(object(1, 167_931_870))])
        let model = MemoryMappingsPresentation(snapshot: snapshot, openFiles: .empty, hasSampled: true)
        let label = model.accessibilityLabel(for: snapshot.objects[0])
        XCTAssertTrue(label.contains("leads to a different filesystem object"), label)
    }
}

/// Counts what the resolver was asked, so a test can prove the filesystem is touched once.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []

    func record(_ path: String) {
        lock.lock(); defer { lock.unlock() }
        seen.append(path)
    }

    var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }
}
