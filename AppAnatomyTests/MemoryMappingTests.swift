import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// What a memory mapping is, and — more importantly — what it is not.
///
/// A mapping says a filesystem object was in a process's address space when the process was
/// read. Every test here defends one of the things it does not say: that the file was read,
/// written, needed, depended on or owned, that a refusal is a zero, or that a path is an
/// identity.
final class MemoryMappingTests: XCTestCase {
    private let bundle = URL(fileURLWithPath: "/Applications/Fixture.app")

    private func identity(_ pid: pid_t) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: 1))
    }

    private func mapping(pid: pid_t = 10, device: UInt32 = 1, inode: UInt64 = 100,
                         path: String = "/Applications/Fixture.app/Contents/MacOS/Fixture",
                         address: UInt64 = 0x1000, size: UInt64 = 0x4000, offset: UInt64 = 0,
                         protection: UInt32 = 5, shareMode: UInt32 = 1,
                         linkCount: UInt16 = 1) -> MemoryMapping {
        MemoryMapping(process: identity(pid),
                      object: FileObjectIdentity(deviceID: device, inode: inode), path: path,
                      address: address, size: size, fileOffset: offset, protection: protection,
                      shareMode: shareMode, linkCount: linkCount, observedAt: Date())
    }

    private func reading(_ pid: pid_t, _ mappings: [MemoryMapping], name: String = "Fixture",
                         anonymous: Int = 0, unidentified: Int = 0) -> ProcessMappingReading {
        ProcessMappingReading(
            process: identity(pid), processName: name,
            mappings: .known(mappings, .observed("Walked regions.", by: .openFiles)),
            anonymousRegionCount: anonymous, unidentifiedRegionCount: unidentified,
            observedAt: Date())
    }

    private func snapshot(_ readings: [ProcessMappingReading]) -> MemoryMappingSnapshot {
        MemoryMappingSnapshot(applicationURL: bundle, readings: readings,
                              startedAt: Date(), completedAt: Date())
    }

    // MARK: Identity and deduplication

    /// The object is the file, not the region. One dylib behind three regions is one object.
    func testSeveralRegionsOfOneFileAreOneObject() {
        let mappings = [
            mapping(address: 0x1000, protection: 5),
            mapping(address: 0x5000, offset: 0x4000, protection: 1),
            mapping(address: 0x9000, offset: 0x8000, protection: 3),
        ]
        let reading = snapshot([reading(10, mappings)])
        XCTAssertEqual(reading.objectCount, 1)
        XCTAssertEqual(reading.regionCount, 3)
        XCTAssertEqual(reading.objects.first?.regionCount, 3)
    }

    func testSeveralProcessesMappingOneFileAreOneObjectWithSeveralHolders() {
        let reading = snapshot([
            reading(10, [mapping(pid: 10)]),
            reading(11, [mapping(pid: 11)]),
            reading(12, [mapping(pid: 12)]),
        ])
        XCTAssertEqual(reading.objectCount, 1)
        XCTAssertEqual(reading.objects.first?.processCount, 3)
    }

    /// The device-and-inode identity is what the open file inspector uses, so an object seen
    /// both ways is one object rather than two paths that happen to match.
    func testIdentityIsTheSameKindTheOpenFileInspectorUses() {
        let mapped = mapping()
        XCTAssertEqual(mapped.object, FileObjectIdentity(deviceID: 1, inode: 100))
        XCTAssertEqual(mapped.object.description, "1:100")
    }

    /// The probe found this on a live Mac: one path, two inodes, because the file was replaced
    /// while the old one stayed mapped. Path is not identity.
    func testOnePathUnderTwoInodesIsTwoObjects() {
        let path = "/Library/Caches/com.apple.iconservices.store/A.isdata"
        let reading = snapshot([reading(10, [
            mapping(inode: 100, path: path),
            mapping(inode: 200, path: path, address: 0x9000),
        ])])
        XCTAssertEqual(reading.objectCount, 2, "Two inodes under one name are two objects.")
        XCTAssertEqual(Set(reading.objects.map(\.displayPath)), [path])
    }

    func testOneObjectSeenUnderTwoPathsKeepsBothRatherThanChoosing() {
        let reading = snapshot([reading(10, [
            mapping(path: "/one/name"),
            mapping(path: "/another/name", address: 0x9000),
        ])])
        XCTAssertEqual(reading.objectCount, 1)
        XCTAssertEqual(reading.objects.first?.observedPaths.map(\.path), ["/one/name", "/another/name"])
    }

    // MARK: What a mapping is not

    /// The wording of everything a reader sees, held to observation.
    func testNothingInThePresentationClaimsUseReadingOrOwnership() {
        let model = MemoryMappingsPresentation(
            snapshot: snapshot([reading(10, [mapping()])]), openFiles: .empty, hasSampled: true)
        let record = model.snapshot.objects[0]
        // The sentences that *assert* something, without the disclaimer that denies it: the
        // explanation's job is to say "not that the process read it", and a naive word scan
        // would reject exactly the sentence doing the work.
        let claims = [model.summary, model.accessibilityLabel(for: record),
                      model.holders(of: record).first?.summary ?? ""].joined(separator: " ")
        for claim in [" read ", " wrote ", "written", "accessed", "owns", "depends", "requires",
                      "loaded by", "used by", "needs"] {
            XCTAssertFalse(claims.lowercased().contains(claim),
                           "The pane says “\(claim)”, which a mapping does not prove.")
        }
        XCTAssertTrue(claims.contains("observed mapped into"), "and it says what it did observe.")
        XCTAssertTrue(model.samplingExplanation.contains("not that the process read it"),
                      "while the explanation denies the reading a mapping does not prove.")
    }

    /// Protection is a capability of the pages. `rw-` is not a record of a write.
    func testProtectionIsStatedAsCapabilityRatherThanActivity() {
        XCTAssertEqual(mapping(protection: 1).protectionDescription, "r--")
        XCTAssertEqual(mapping(protection: 3).protectionDescription, "rw-")
        XCTAssertEqual(mapping(protection: 5).protectionDescription, "r-x")
        XCTAssertTrue(mapping(protection: 3).isWritable)
        XCTAssertFalse(mapping(protection: 3).isExecutable)
    }

    /// An executable mapping of a dylib is not a declared dependency: the Mach-O load commands
    /// are a different question, answered by a different inspector.
    func testAnExecutableMappingIsNotADependencyClaim() {
        let record = MappedFileRecord(object: FileObjectIdentity(deviceID: 1, inode: 100),
                                      mappings: [mapping(protection: 5)], bundlePrefix: nil)
        XCTAssertTrue(record.isExecutable)
        let model = MemoryMappingsPresentation(snapshot: snapshot([reading(10, [mapping(protection: 5)])]),
                                               openFiles: .empty, hasSampled: true)
        XCTAssertFalse(model.accessibilityLabel(for: record).lowercased().contains("depend"))
        XCTAssertFalse(model.accessibilityLabel(for: record).lowercased().contains("links"))
    }

    /// Address space, not memory: five processes mapping one file occupy five address spaces.
    func testMappedAddressSpaceIsNamedForWhatItMeasures() {
        let record = MappedFileRecord(
            object: FileObjectIdentity(deviceID: 1, inode: 100),
            mappings: [mapping(pid: 10, size: 0x1000), mapping(pid: 11, size: 0x1000)],
            bundlePrefix: nil)
        XCTAssertEqual(record.mappedAddressSpace, 0x2000)
    }

    // MARK: Open files beside mappings

    /// One object, two observations, and nothing that says either caused the other.
    func testAnObjectSeenBothWaysIsOneObjectWithTwoObservations() {
        let object = FileObjectIdentity(deviceID: 1, inode: 100)
        let descriptor = OpenFileDescriptor(
            process: identity(10), descriptor: 7, path: "/Applications/Fixture.app/x",
            isPathComplete: true, kind: .regularFile, object: object, linkCount: 1, sizeBytes: 10,
            access: OpenFileInspector.accessMode(0x1), observedAt: Date())
        let open = OpenFileSnapshot(
            applicationURL: bundle,
            readings: [ProcessFileReading(process: identity(10), processName: "Fixture",
                                          descriptors: .known([descriptor], .observed("read", by: .openFiles)),
                                          observedAt: Date())],
            startedAt: Date(), completedAt: Date())
        let model = MemoryMappingsPresentation(
            snapshot: snapshot([reading(10, [mapping()])]), openFiles: open, hasSampled: true)
        let record = model.snapshot.objects[0]

        XCTAssertEqual(model.openDescriptorCount(for: record), 1)
        let spoken = model.accessibilityLabel(for: record)
        XCTAssertTrue(spoken.contains("also held open"))
        for causal in ["because", "caused", "so it", "keeps it open", "opened it"] {
            XCTAssertFalse(spoken.lowercased().contains(causal),
                           "“\(spoken)” explains one observation with the other.")
        }
    }

    func testAnObjectMappedButNotOpenSaysNothingAboutDescriptors() {
        let model = MemoryMappingsPresentation(
            snapshot: snapshot([reading(10, [mapping()])]), openFiles: .empty, hasSampled: true)
        XCTAssertNil(model.openDescriptorCount(for: model.snapshot.objects[0]))
    }

    // MARK: Search

    func testSearchNarrowsToNameOrPathOrIdentity() {
        let reading = snapshot([reading(10, [
            mapping(inode: 100, path: "/usr/lib/dyld"),
            mapping(inode: 200, path: "/Applications/Fixture.app/Contents/Resources/Assets.car",
                    address: 0x9000),
        ])])
        func matches(_ query: String) -> [String] {
            MemoryMappingsPresentation(snapshot: reading, openFiles: .empty, hasSampled: true,
                                       searchText: query)
                .groups.flatMap(\.objects).map(\.name)
        }
        XCTAssertEqual(matches("dyld"), ["dyld"])
        XCTAssertEqual(matches("Assets"), ["Assets.car"])
        XCTAssertEqual(matches("/usr/lib"), ["dyld"], "A path fragment finds it too.")
        XCTAssertEqual(matches("1:200"), ["Assets.car"], "And so does the object identity.")
        XCTAssertEqual(matches("").count, 2)
    }

    func testASearchThatMatchesNothingSaysSoRatherThanLookingEmpty() {
        let model = MemoryMappingsPresentation(
            snapshot: snapshot([reading(10, [mapping()])]), openFiles: .empty, hasSampled: true,
            searchText: "nothing-matches-this")
        XCTAssertTrue(model.isFilteredToNothing)
        XCTAssertEqual(model.matchedObjectCount, 0)
        XCTAssertEqual(model.state, .observed, "Filtered to nothing is not nothing observed.")
    }

    // MARK: Coverage

    func testEveryProcessAnsweringIsCompleteCoverage() {
        let reading = snapshot([reading(10, [mapping()]), reading(11, [mapping(pid: 11)])])
        XCTAssertEqual(reading.coverage.extent, .complete)
        XCTAssertEqual(reading.coverage.inspectedProcessCount, 2)
    }

    func testARefusalIsPartialCoverageAndNeverAZero() {
        let refused = ProcessMappingReading(
            process: identity(11), processName: "Helper",
            mappings: .absent(.accessRestricted(because: "macOS does not let this user read it.")),
            observedAt: Date())
        let reading = snapshot([reading(10, [mapping()]), refused])

        XCTAssertEqual(reading.coverage.extent, .partial)
        XCTAssertEqual(reading.coverage.restrictedProcessCount, 1)
        XCTAssertEqual(reading.objectCount, 1, "What was observed still stands.")
        let model = MemoryMappingsPresentation(snapshot: reading, openFiles: .empty, hasSampled: true)
        XCTAssertEqual(model.state, .observed)
        XCTAssertTrue(try XCTUnwrap(model.coverageNotice).contains("does not weaken any observation"))
    }

    func testNoProcessAnsweringIsNotAMeasurementOfZero() {
        let refused = ProcessMappingReading(
            process: identity(10), processName: "Fixture",
            mappings: .absent(.accessRestricted(because: "Refused.")), observedAt: Date())
        let model = MemoryMappingsPresentation(snapshot: snapshot([refused]), openFiles: .empty,
                                               hasSampled: true)
        XCTAssertEqual(model.state, .nothingInspected)
        XCTAssertTrue(try! XCTUnwrap(model.emptyMessage).contains("not a measurement of zero"))
    }

    func testAProcessThatDisappearedIsUnavailableRatherThanRestricted() {
        let gone = ProcessMappingReading(
            process: identity(10), processName: "Fixture",
            mappings: .absent(.unavailable(because: "It exited before it could be read.")),
            observedAt: Date())
        let reading = snapshot([gone])
        XCTAssertEqual(reading.coverage.exitedProcessCount, 1)
        XCTAssertEqual(reading.coverage.restrictedProcessCount, 0)
    }

    func testEveryProcessAnsweringNothingIsACompleteAnswer() {
        let model = MemoryMappingsPresentation(snapshot: snapshot([reading(10, [])]),
                                               openFiles: .empty, hasSampled: true)
        XCTAssertEqual(model.state, .nothingObserved)
        XCTAssertTrue(try! XCTUnwrap(model.emptyMessage).contains("Every process answered"))
    }

    func testNotRunningIsNotZeroMappedFiles() {
        let model = MemoryMappingsPresentation(snapshot: snapshot([]), openFiles: .empty,
                                               hasSampled: true)
        XCTAssertEqual(model.state, .notRunning)
        let message = try! XCTUnwrap(model.emptyMessage)
        XCTAssertTrue(message.contains("Nothing here was measured as zero."))
        XCTAssertFalse(message.contains("0 "))
    }

    // MARK: Regions the reading leaves out

    /// Anonymous regions are the overwhelming majority of a process's address space. They are
    /// counted so a reader knows what this reading is not about, and never listed as files.
    func testAnonymousRegionsAreCountedRatherThanShownAsFiles() {
        let reading = snapshot([reading(10, [mapping()], anonymous: 204_363)])
        XCTAssertEqual(reading.anonymousRegionCount, 204_363)
        XCTAssertEqual(reading.objectCount, 1)
        let model = MemoryMappingsPresentation(snapshot: reading, openFiles: .empty, hasSampled: true)
        XCTAssertTrue(try! XCTUnwrap(model.anonymousNotice).contains("no file behind them"))
    }

    /// The kernel sometimes reports a path with no vnode identity. Inventing one would be a
    /// fact nobody observed.
    func testAPathWithoutIdentityIsCountedRatherThanTurnedIntoAnObject() {
        let reading = snapshot([reading(10, [mapping()], unidentified: 6)])
        XCTAssertEqual(reading.unidentifiedRegionCount, 6)
        XCTAssertEqual(reading.objectCount, 1)
        let model = MemoryMappingsPresentation(snapshot: reading, openFiles: .empty, hasSampled: true)
        XCTAssertTrue(try! XCTUnwrap(model.unidentifiedNotice)
            .contains("would be a fact the kernel did not report"))
    }

    func testAnObjectWhoseNameWasRemovedIsStillObservedAsMapped() {
        let reading = snapshot([reading(10, [mapping(linkCount: 0)])])
        let record = reading.objects[0]
        XCTAssertTrue(record.isDeletedButMapped)
        let model = MemoryMappingsPresentation(snapshot: reading, openFiles: .empty, hasSampled: true)
        XCTAssertTrue(model.accessibilityLabel(for: record)
            .contains("its last name was removed while it stayed mapped"))
    }

    // MARK: A walk that stopped early

    /// The defect this test exists for: a walk interrupted part way used to return its partial
    /// list as though it were the whole address space. A beginning reported as a whole is the
    /// same mistake as a refusal reported as a zero.
    func testAWalkThatStoppedEarlySaysSoAndStaysKnown() throws {
        let partial = ProcessMappingReading(
            process: identity(10), processName: "Fixture",
            mappings: .known([mapping()], .observed("Walked 12 regions.", by: .openFiles)),
            endedEarly: "Fixture (PID 10) exited while its regions were being read, after 12 regions. What was read stands; whether it is all of them is not known.",
            observedAt: Date())
        let reading = snapshot([partial])

        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(reading.incompleteReadings.count, 1)
        XCTAssertEqual(reading.objectCount, 1, "What was read still stands.")
        XCTAssertEqual(reading.coverage.inspectedProcessCount, 1,
                       "It answered, so coverage counts it as inspected — a different axis.")

        let model = MemoryMappingsPresentation(snapshot: reading, openFiles: .empty, hasSampled: true)
        let notice = try XCTUnwrap(model.incompleteNotice)
        XCTAssertTrue(notice.contains("not read to the end"))
        XCTAssertTrue(notice.contains("whether it is all of them is not known"))
    }

    func testACompleteWalkSaysNothingAboutStoppingEarly() {
        let reading = snapshot([reading(10, [mapping()])])
        XCTAssertTrue(reading.incompleteReadings.isEmpty)
        let model = MemoryMappingsPresentation(snapshot: reading, openFiles: .empty, hasSampled: true)
        XCTAssertNil(model.incompleteNotice)
    }

    func testAnInterruptedWalkIsCarriedIntoTheExport() throws {
        let partial = ProcessMappingReading(
            process: identity(10), processName: "Fixture",
            mappings: .known([mapping()], .observed("Walked 12 regions.", by: .openFiles)),
            endedEarly: "It exited while its regions were being read.", observedAt: Date())
        let document = OpenFileExport.document(.empty, application: bundle,
                                               mappings: snapshot([partial]))
        let block = try XCTUnwrap(document.memoryMappings)
        XCTAssertEqual(block.incompleteReadings.count, 1)
        XCTAssertEqual(block.incompleteReadings.first?.pid, 10)
        XCTAssertEqual(block.incompleteReadings.first?.reason, "It exited while its regions were being read.")

        let markdown = OpenFileExport.markdown(.empty, application: bundle,
                                               mappings: snapshot([partial]))
        XCTAssertTrue(markdown.contains("It exited while its regions were being read."))
    }

    // MARK: Address space is not memory

    /// A bare byte count beside a process count reads as "memory used". This one may not.
    func testAddressSpaceIsAlwaysNamedAsAddressSpace() {
        let described = MemoryMappingsPresentation.addressSpaceDescription(0x2000)
        XCTAssertTrue(described.hasSuffix(" of address space"), "“\(described)” could be read as memory.")
        for wrong in ["memory used", "memory usage", "ram", "footprint", "resident", "consumed"] {
            XCTAssertFalse(described.lowercased().contains(wrong))
        }

        let record = MappedFileRecord(object: FileObjectIdentity(deviceID: 1, inode: 100),
                                      mappings: [mapping(pid: 10), mapping(pid: 11)],
                                      bundlePrefix: nil)
        let model = MemoryMappingsPresentation(
            snapshot: snapshot([reading(10, [mapping(pid: 10)]), reading(11, [mapping(pid: 11)])]),
            openFiles: .empty, hasSampled: true)
        let spoken = model.accessibilityLabel(for: record)
        XCTAssertTrue(spoken.contains("of address space"),
                      "The row speaks the number, so it speaks what the number is.")
        for wrong in ["memory used", "footprint", "resident"] {
            XCTAssertFalse(spoken.lowercased().contains(wrong))
        }
    }

    /// The export field is named for what it holds, and is bytes of address space.
    func testTheExportNamesAddressSpaceRatherThanMemory() throws {
        let document = OpenFileExport.document(
            .empty, application: bundle,
            mappings: snapshot([reading(10, [mapping(size: 0x1000), mapping(pid: 10, address: 0x9000, size: 0x1000)])]))
        let object = try XCTUnwrap(document.memoryMappings?.objects.first)
        XCTAssertEqual(object.mappedAddressSpaceBytes, 0x2000)
        let json = try OpenFileExport.json(.empty, application: bundle,
                                           mappings: snapshot([reading(10, [mapping()])]))
        XCTAssertTrue(json.contains("mappedAddressSpaceBytes"))
        for wrong in ["memoryUsed", "memoryUsage", "residentBytes", "footprintBytes"] {
            XCTAssertFalse(json.contains(wrong))
        }
    }

    // MARK: Order

    func testTheSameReadingAlwaysProducesTheSameOrder() {
        let mappings = [mapping(inode: 300, path: "/z", address: 0x1000),
                        mapping(inode: 100, path: "/a", address: 0x5000),
                        mapping(inode: 200, path: "/m", address: 0x9000)]
        let first = snapshot([reading(10, mappings)]).objects.map(\.displayPath)
        let second = snapshot([reading(10, mappings.reversed())]).objects.map(\.displayPath)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first, ["/a", "/m", "/z"])
    }

    // MARK: Capability

    /// The report may only claim the feature once it exists, and must say what it cannot do.
    func testTheCapabilityReportSaysWhatAMappingDoesNotProve() throws {
        let plain = OpenFileCapability.report(for: .empty)
        let mapped = OpenFileCapability.report(for: .empty, mappings: snapshot([reading(10, [mapping()])]))

        let before = try XCTUnwrap(plain.features.first { $0.key == "memoryMappedFiles" })
        XCTAssertEqual(before.state, .notImplemented)

        let after = try XCTUnwrap(mapped.features.first { $0.key == "memoryMappedFiles" })
        XCTAssertEqual(after.state, .supportedWithCaveat)
        XCTAssertEqual(after.observedCount, 1)
        XCTAssertTrue(after.explanation.contains("does not say the process read it"))
        XCTAssertTrue(after.explanation.contains("counted rather than turned into an object"))
    }

    // MARK: Export

    func testTheExportKeepsItsSchemaAndAddsMappingsBeside() throws {
        let reading = snapshot([reading(10, [mapping(), mapping(address: 0x9000)])])
        let document = OpenFileExport.document(.empty, application: bundle, mappings: reading)
        XCTAssertEqual(document.schema, "appanatomy.open-files/1")
        let block = try XCTUnwrap(document.memoryMappings)
        XCTAssertEqual(block.objectCount, 1)
        XCTAssertEqual(block.regionCount, 2)
        XCTAssertEqual(block.objects.first?.regions.count, 2)
        XCTAssertTrue(block.note.contains("does not say the process read it"))
    }

    /// A document without the block says nothing about mappings, which is not the same as
    /// saying there were none.
    func testADocumentWithoutAMappingReadingOmitsTheBlockRatherThanEmptyingIt() {
        let document = OpenFileExport.document(.empty, application: bundle)
        XCTAssertNil(document.memoryMappings)
    }

    func testTheExportIsDeterministicAndRoundTrips() throws {
        let reading = snapshot([reading(10, [mapping()]), reading(11, [mapping(pid: 11)])])
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = try OpenFileExport.json(.empty, application: bundle, mappings: reading, now: now)
        let second = try OpenFileExport.json(.empty, application: bundle, mappings: reading, now: now)
        XCTAssertEqual(first, second)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(OpenFileExport.Document.self, from: Data(first.utf8))
        XCTAssertEqual(decoded.memoryMappings?.objectCount, 1)
        XCTAssertEqual(decoded.memoryMappings?.regionCount, 2)
    }

    func testTheMarkdownReportsMappingsWithoutClaimingUse() {
        let reading = snapshot([reading(10, [mapping()])])
        let markdown = OpenFileExport.markdown(.empty, application: bundle, mappings: reading)
        XCTAssertTrue(markdown.contains("## Memory Mappings"))
        XCTAssertTrue(markdown.contains("does not say the process read it"))
        for claim in ["used by", "read by", "written by", "depends on"] {
            XCTAssertFalse(markdown.lowercased().contains(claim))
        }
        XCTAssertTrue(markdown.contains("observed mapped into memory"))
    }

    func testTheMarkdownSaysNothingWasRunningRatherThanZero() {
        let markdown = OpenFileExport.markdown(.empty, application: bundle, mappings: snapshot([]))
        XCTAssertTrue(markdown.contains("Nothing here was measured as zero."))
    }
}
