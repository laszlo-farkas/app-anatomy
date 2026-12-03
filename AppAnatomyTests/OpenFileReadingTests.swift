import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The `libproc` reading path: one process, one determination, and the reasons there is none.
///
/// The cases that cannot be produced on demand — a refusal, a process that exits mid-read, a
/// descriptor that closes between the listing and the detail — are driven through the
/// inspector's two injected system calls. Everything that *can* be produced for real is, because
/// the point of several of these tests is to pin down what macOS actually does rather than what
/// this code believes it does.
final class OpenFileReadingTests: XCTestCase {
    // MARK: Fixtures

    private func process(pid: pid_t = 4242, name: String = "Example Helper",
                         started: Date = Date(timeIntervalSince1970: 1_000)) -> RunningProcess {
        RunningProcess(
            identity: ProcessIdentity(pid: pid, startedAt: started),
            parentID: 1, name: name,
            executableURL: URL(fileURLWithPath: "/Applications/Example.app/Contents/MacOS/Example"),
            component: "Contents/MacOS/Example", classification: .main)
    }

    private func currentProcess() -> RunningProcess {
        RunningProcess(
            identity: ProcessIdentity(pid: getpid(), startedAt: Date()),
            parentID: getppid(), name: "tests",
            executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]),
            component: "tests", classification: .main)
    }

    /// An inspector whose kernel is whatever the test says it is.
    private func inspector(listing: DescriptorListing,
                           vnode: @escaping @Sendable (pid_t, Int32) -> ListedVnode?
                               = { _, _ in nil }) -> OpenFileInspector {
        var inspector = OpenFileInspector()
        inspector.listDescriptors = { _, _ in listing }
        inspector.describeVnode = vnode
        return inspector
    }

    private static func vnode(path: String = "/tmp/example.db", type: Int32 = 1, flags: UInt32 = 0x1,
                       device: UInt32 = 16_777_233, inode: UInt64 = 99, links: UInt16 = 1,
                       size: Int64 = 4_096) -> ListedVnode {
        ListedVnode(openFlags: flags, vnodeType: type, deviceID: device, inode: inode,
                    linkCount: links, sizeBytes: size, path: path)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    // MARK: Process identity

    func testTheReadingKeepsTheProcessIdentityItWasGiven() {
        let subject = process()
        let reading = inspector(listing: .listed([])).read(subject)
        XCTAssertEqual(reading.process, subject.identity)
        XCTAssertEqual(reading.process.startedAt, subject.identity.startedAt,
                       "A PID alone is not an identity; the start time has to survive the read.")
        XCTAssertEqual(reading.processName, "Example Helper")
        XCTAssertEqual(reading.component, "Contents/MacOS/Example",
                       "Component attribution is carried through from the process inspector, not redone.")
    }

    func testEveryDescriptorCarriesTheProcessIdentityRatherThanAName() {
        let subject = process()
        let reading = inspector(listing: .listed([ListedDescriptor(descriptor: 7, type: UInt32(PROX_FDTYPE_VNODE))]),
                                vnode: { _, _ in Self.vnode() }).read(subject)
        let descriptor = try? XCTUnwrap(reading.descriptors.value?.first)
        XCTAssertEqual(descriptor?.process, subject.identity)
    }

    // MARK: Successful readings

    func testAVnodeDescriptorIsReadIntoAnObservation() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 9, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode(path: "/Users/someone/Library/Example/app.db", size: 8_192) }
        ).read(process())
        let files = try XCTUnwrap(reading.descriptors.value)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files[0].descriptor, 9)
        XCTAssertEqual(files[0].path, "/Users/someone/Library/Example/app.db")
        XCTAssertTrue(files[0].isPathComplete)
        XCTAssertEqual(files[0].sizeBytes, 8_192)
    }

    func testARegularFileAndADirectoryAreClassifiedApart() throws {
        let listing = DescriptorListing.listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_VNODE)),
        ])
        let reading = inspector(listing: listing, vnode: { _, fd in
            fd == 3 ? Self.vnode(path: "/tmp/a.db", type: 1, inode: 1)
                    : Self.vnode(path: "/tmp/folder", type: 2, inode: 2)
        }).read(process())
        let files = try XCTUnwrap(reading.descriptors.value)
        XCTAssertEqual(files.first { $0.descriptor == 3 }?.kind, .regularFile)
        XCTAssertEqual(files.first { $0.descriptor == 4 }?.kind, .directory)
    }

    func testOnlyARegularFileCarriesASize() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode(path: "/tmp/folder", type: 2, size: 640) }).read(process())
        XCTAssertNil(try XCTUnwrap(reading.descriptors.value).first?.sizeBytes,
                     "A directory's vnode size is not a file size and is not reported as one.")
    }

    func testTheKernelsVnodeTypesAreMappedAcrossTheirWholeRange() {
        XCTAssertEqual(VnodeKind(vnodeType: 1), .regularFile)
        XCTAssertEqual(VnodeKind(vnodeType: 2), .directory)
        XCTAssertEqual(VnodeKind(vnodeType: 3), .blockDevice)
        XCTAssertEqual(VnodeKind(vnodeType: 4), .characterDevice)
        XCTAssertEqual(VnodeKind(vnodeType: 5), .symbolicLink)
        XCTAssertEqual(VnodeKind(vnodeType: 6), .socket)
        XCTAssertEqual(VnodeKind(vnodeType: 7), .namedPipe)
        XCTAssertEqual(VnodeKind(vnodeType: 0), .unknown)
        XCTAssertEqual(VnodeKind(vnodeType: 99), .unknown, "An unrecognised type is unknown, not a file.")
    }

    // MARK: Known empty

    func testAProcessWithNoFilesystemDescriptorsIsKnownEmptyRatherThanAbsent() throws {
        let reading = inspector(listing: .listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_SOCKET)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_KQUEUE)),
        ])).read(process())
        let files = try XCTUnwrap(reading.descriptors.value,
                                  "A successful reading that found nothing is an answer, not an absence.")
        XCTAssertTrue(files.isEmpty)
        XCTAssertNil(reading.descriptors.absence)
        XCTAssertNotNil(reading.descriptors.confidence,
                        "Known-empty still rests on evidence: the kernel was asked and answered.")
    }

    func testAnEmptyDescriptorListIsKnownEmpty() throws {
        let reading = inspector(listing: .listed([])).read(process())
        XCTAssertEqual(try XCTUnwrap(reading.descriptors.value).count, 0)
    }

    func testSocketDescriptorsAreCountedRatherThanDroppedSilently() {
        let reading = inspector(listing: .listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_SOCKET)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_SOCKET)),
            ListedDescriptor(descriptor: 5, type: UInt32(PROX_FDTYPE_PIPE)),
        ])).read(process())
        XCTAssertEqual(reading.socketDescriptorCount, 2,
                       "Sockets belong to another inspector, which is not the same as not existing.")
        XCTAssertEqual(reading.listedDescriptorCount, 3)
    }

    // MARK: Absence

    func testARefusedListingIsAccessRestrictedAndNotAnEmptyAnswer() throws {
        let reading = inspector(listing: .failed(code: EPERM)).read(process())
        XCTAssertNil(reading.descriptors.value,
                     "A refusal must never arrive as a process with no open files.")
        let absence = try XCTUnwrap(reading.descriptors.absence)
        XCTAssertEqual(absence.reason, .accessRestricted)
        XCTAssertNil(absence.remediation,
                     "Nothing the reader can do lifts this, so no remedy is offered.")
        XCTAssertTrue(absence.explanation.contains("Example Helper"))
    }

    func testADeniedListingIsAlsoAccessRestricted() {
        XCTAssertEqual(inspector(listing: .failed(code: EACCES)).read(process())
            .descriptors.absence?.reason, .accessRestricted)
    }

    func testAProcessThatExitedIsUnavailableAndNotRestrictedOrEmpty() throws {
        let reading = inspector(listing: .failed(code: ESRCH)).read(process())
        XCTAssertNil(reading.descriptors.value)
        let absence = try XCTUnwrap(reading.descriptors.absence)
        XCTAssertEqual(absence.reason, .unavailable)
        XCTAssertNotEqual(absence.reason, .accessRestricted,
                          "A process that exited is not a permission problem.")
        XCTAssertTrue(absence.explanation.contains("exited"))
    }

    func testAnUnrecognisedFailureIsUnreadableAndKeepsTheSystemError() throws {
        let reading = inspector(listing: .failed(code: EINVAL)).read(process())
        let absence = try XCTUnwrap(reading.descriptors.absence)
        XCTAssertEqual(absence.reason, .unreadable)
        XCTAssertNotEqual(absence.reason, .unknown,
                          "A known errno is not a catch-all unknown.")
        XCTAssertTrue(absence.explanation.contains("errno \(EINVAL)"),
                      "The system error is preserved for whoever reads the export.")
    }

    func testTheThreeFailuresAreThreeDifferentAnswers() {
        let subject = process()
        let reasons = [EPERM, ESRCH, EINVAL].map {
            OpenFileInspector.absence(listingFailed: $0, process: subject).reason
        }
        XCTAssertEqual(Set(reasons).count, 3, "A refusal, an exit and a failure are not one reason.")
    }

    // MARK: Descriptor race

    func testADescriptorThatClosesMidReadIsSkippedWithoutFailingTheReading() throws {
        let listing = DescriptorListing.listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_VNODE)),
        ])
        let reading = inspector(listing: listing, vnode: { _, fd in
            fd == 3 ? Self.vnode(path: "/tmp/survivor.db") : nil
        }).read(process())
        let files = try XCTUnwrap(reading.descriptors.value,
                                  "One descriptor going away does not cost the whole reading.")
        XCTAssertEqual(files.map(\.path), ["/tmp/survivor.db"])
        XCTAssertEqual(reading.volatileDescriptorCount, 1)
    }

    func testLosingEveryDescriptorToTheRaceIsNotAnEmptyAnswer() throws {
        let listing = DescriptorListing.listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_VNODE)),
        ])
        let reading = inspector(listing: listing).read(process())
        XCTAssertNil(reading.descriptors.value,
                     "The listing proved files were open, so 'none are open' was never established.")
        XCTAssertEqual(reading.descriptors.absence?.reason, .unknown)
        XCTAssertEqual(reading.volatileDescriptorCount, 2)
    }

    func testAVnodeWithNoPathIsNotInventedAndIsCountedApartFromTheRace() throws {
        let listing = DescriptorListing.listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_VNODE)),
        ])
        let reading = inspector(listing: listing, vnode: { _, fd in
            fd == 3 ? Self.vnode(path: "/tmp/named.db") : Self.vnode(path: "")
        }).read(process())
        XCTAssertEqual(try XCTUnwrap(reading.descriptors.value).map(\.path), ["/tmp/named.db"])
        XCTAssertEqual(reading.unnamedDescriptorCount, 1)
        XCTAssertEqual(reading.volatileDescriptorCount, 0,
                       "A vnode the kernel described without a name did not race away.")
    }

    /// The two ways a filesystem descriptor can go undescribed are different facts, and neither
    /// on its own lets the reading claim that nothing was open.
    func testDescribingNoneOfTheFilesystemDescriptorsIsNotAnEmptyAnswer() throws {
        let listing = DescriptorListing.listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_VNODE)),
        ])
        let reading = inspector(listing: listing, vnode: { _, fd in
            fd == 3 ? nil : Self.vnode(path: "")
        }).read(process())
        XCTAssertNil(reading.descriptors.value,
                     "One raced away and one had no name. Neither of them was 'no file'.")
        XCTAssertEqual(reading.descriptors.absence?.reason, .unknown)
        XCTAssertEqual(reading.volatileDescriptorCount, 1)
        XCTAssertEqual(reading.unnamedDescriptorCount, 1)
    }

    func testAVnodeWithNoPathAloneStillPreventsAnEmptyClaim() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode(path: "") }).read(process())
        XCTAssertNil(reading.descriptors.value,
                     "A vnode is open. That it cannot be named is not the same as it not being there.")
        XCTAssertEqual(reading.unnamedDescriptorCount, 1)
    }

    func testAPathThatDoesNotStartAtTheRootIsMarkedIncomplete() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode(path: "folders/69/T/truncated.db") }).read(process())
        let descriptor = try XCTUnwrap(reading.descriptors.value?.first)
        XCTAssertFalse(descriptor.isPathComplete)
        XCTAssertEqual(descriptor.path, "folders/69/T/truncated.db",
                       "Reported as it came. Nothing is prefixed onto it to make it look whole.")
    }

    // MARK: Filesystem identity

    func testDeviceAndInodeSurviveTheReading() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode(device: 16_777_233, inode: 167_123_934) }).read(process())
        let descriptor = try XCTUnwrap(reading.descriptors.value?.first)
        XCTAssertEqual(descriptor.object, FileObjectIdentity(deviceID: 16_777_233, inode: 167_123_934))
    }

    func testTheDescriptorNumberIsNotTheFileIdentity() throws {
        let listing = DescriptorListing.listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_VNODE)),
        ])
        // Two descriptors of one process on one file, which is what happens when something is
        // opened twice.
        let reading = inspector(listing: listing, vnode: { _, _ in Self.vnode(inode: 77) })
            .read(process())
        let files = try XCTUnwrap(reading.descriptors.value)
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files[0].object, files[1].object, "Same file: one identity.")
        XCTAssertNotEqual(files[0].id, files[1].id, "Different observations: two of them.")
    }

    func testTwoDescriptorsOnDifferentFilesDoNotShareAnIdentity() throws {
        let listing = DescriptorListing.listed([
            ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE)),
            ListedDescriptor(descriptor: 4, type: UInt32(PROX_FDTYPE_VNODE)),
        ])
        let reading = inspector(listing: listing, vnode: { _, fd in
            Self.vnode(path: "/tmp/\(fd).db", inode: UInt64(fd))
        }).read(process())
        let files = try XCTUnwrap(reading.descriptors.value)
        XCTAssertNotEqual(files[0].object, files[1].object)
    }

    // MARK: Access mode

    func testAccessModeIsDecodedFromTheKernelsOwnFlagBits() {
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: 0x1), .read)
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: 0x2), .write)
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: 0x3), .readWrite)
    }

    /// The whole reason this decoder exists. `open(2)` and the kernel disagree by one, so a
    /// decoder written against the `O_*` constants is wrong in the most confident possible way.
    func testTheDecoderDoesNotUseOpenTwosConstants() {
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: UInt32(O_WRONLY)), .read,
                       "The bit O_WRONLY names is the kernel's read bit. Reading them as the same thing inverts every answer.")
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: UInt32(O_RDWR)), .write)
        XCTAssertNil(OpenFileAccessMode(kernelOpenFlags: UInt32(O_RDONLY)),
                     "O_RDONLY is zero, and zero is not a mode the kernel ever reports.")
    }

    func testOtherOpenFlagsDoNotChangeTheAccessMode() {
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: 0xa), .write,
                       "O_APPEND sets a high bit. A write that appends is still a write.")
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: 0x1_0003), .readWrite)
        XCTAssertEqual(OpenFileAccessMode(kernelOpenFlags: 0x9), .read)
    }

    func testFlagsWithNeitherAccessBitYieldNoAccessModeRatherThanAGuess() throws {
        let determination = OpenFileInspector.accessMode(0x8)
        XCTAssertNil(determination.value, "Nothing is guessed from a flag word that says nothing.")
        XCTAssertEqual(determination.absence?.reason, .unavailable)
        XCTAssertTrue(try XCTUnwrap(determination.explanation).contains("0x8"))
    }

    func testAccessModeConfidenceIsDerivedFromItsEvidenceRatherThanAsserted() throws {
        let determination = OpenFileInspector.accessMode(0x3)
        let confidence = try XCTUnwrap(determination.confidence)
        XCTAssertEqual(confidence.level, .likely,
                       "The bits are observed, but their meaning is undocumented. Confirmed would overstate it.")
        let evidence = try XCTUnwrap(confidence.evidence.first)
        XCTAssertEqual(evidence.strength, .strong)
        XCTAssertEqual(evidence.source, .openFiles)
        XCTAssertEqual(evidence.origin, .kernel)
        XCTAssertEqual(Confidence(evidence: confidence.evidence)?.level, confidence.level,
                       "The level is what the shared derivation makes of this evidence, not a literal.")
    }

    func testTheListingItselfIsDecisiveEvidence() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode() }).read(process())
        let confidence = try XCTUnwrap(reading.descriptors.confidence)
        XCTAssertEqual(confidence.level, .confirmed,
                       "The kernel naming its own descriptor is as direct as an observation gets.")
        XCTAssertEqual(confidence.evidence.first?.origin, .kernel)
        XCTAssertEqual(confidence.evidence.first?.kind, .openFileDescriptor)
    }

    // MARK: Deleted but open

    func testDeletedButOpenIsReadFromTheLinkCount() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode(links: 0, size: 512) }).read(process())
        let descriptor = try XCTUnwrap(reading.descriptors.value?.first)
        XCTAssertTrue(descriptor.isDeletedButOpen)
        XCTAssertEqual(descriptor.sizeBytes, 512,
                       "The object is still there and still has a size; only its name is gone.")
    }

    func testAFileWithALinkIsNotReportedAsDeleted() throws {
        let reading = inspector(
            listing: .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))]),
            vnode: { _, _ in Self.vnode(links: 1) }).read(process())
        XCTAssertFalse(try XCTUnwrap(reading.descriptors.value?.first).isDeletedButOpen)
    }

    // MARK: Against the real kernel
    //
    // These are the tests that fail if a future macOS changes what this engine assumes. They
    // run against this test process, so no installed application is involved.

    func testARealFileThisProcessOpenedIsReadWithItsMetadata() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("real.bin")
        try Data(repeating: 7, count: 2_048).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        let reading = OpenFileInspector().read(currentProcess())
        let descriptors = try XCTUnwrap(reading.descriptors.value)
        let found = try XCTUnwrap(descriptors.first { $0.path == file.canonicalPath })
        XCTAssertEqual(found.kind, .regularFile)
        XCTAssertEqual(found.sizeBytes, 2_048)
        XCTAssertFalse(found.isDeletedButOpen)
        XCTAssertTrue(found.isPathComplete)

        // The identity the kernel reports has to match what the filesystem says it is.
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(found.object.inode, try XCTUnwrap(attributes[.systemFileNumber] as? UInt64))
    }

    /// Pins the platform assumption the access mode rests on. If a macOS release changes how a
    /// descriptor's flags are reported, this fails rather than the interface quietly inverting.
    func testTheRealKernelReportsAccessModesTheWayTheDecoderExpects() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("modes.bin")
        try Data("hello".utf8).write(to: file)

        func mode(opening flags: Int32) throws -> OpenFileAccessMode? {
            let fd = open(file.path, flags)
            XCTAssertGreaterThanOrEqual(fd, 0, "Could not open the fixture.")
            defer { close(fd) }
            let reading = OpenFileInspector().read(currentProcess())
            let descriptors = try XCTUnwrap(reading.descriptors.value)
            return try XCTUnwrap(descriptors.first { $0.descriptor == fd }).access.value
        }

        XCTAssertEqual(try mode(opening: O_RDONLY), .read)
        XCTAssertEqual(try mode(opening: O_WRONLY), .write)
        XCTAssertEqual(try mode(opening: O_RDWR), .readWrite)
        XCTAssertEqual(try mode(opening: O_WRONLY | O_APPEND), .write,
                       "Appending is a write. It must not become a read/write.")
    }

    func testTheRealKernelReportsADeletedButOpenFileAsHavingNoLinks() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("vanishing.bin")
        try Data("still here".utf8).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let path = file.canonicalPath
        try FileManager.default.removeItem(at: file)

        let reading = OpenFileInspector().read(currentProcess())
        let found = try XCTUnwrap(reading.descriptors.value?.first { $0.path == path })
        XCTAssertTrue(found.isDeletedButOpen,
                      "The name is gone and the descriptor keeps the object alive.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path),
                       "The observation came from the kernel, and the filesystem agrees the name has gone.")
    }

    /// The path a descriptor carries is the resolved one. There is no way to recover the string
    /// the process passed to `open()`, and this records that rather than pretending otherwise.
    func testTheReportedPathIsTheResolvedTargetOfASymbolicLink() throws {
        let directory = try temporaryDirectory()
        let target = directory.appendingPathComponent("target.bin")
        try Data("t".utf8).write(to: target)
        let link = directory.appendingPathComponent("link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let fd = open(link.path, O_RDONLY)
        defer { close(fd) }
        let reading = OpenFileInspector().read(currentProcess())
        let found = try XCTUnwrap(reading.descriptors.value?.first { $0.descriptor == fd })
        XCTAssertEqual(found.path, target.canonicalPath)
        XCTAssertNotEqual(found.path, link.path,
                          "The kernel names the vnode, not the way in. Calling this the opened path would be a claim we cannot make.")
        XCTAssertEqual(found.kind, .regularFile, "The descriptor is on the target, not on the link.")
    }

    func testARealProcessThisUserMayNotInspectIsRestrictedRatherThanEmpty() throws {
        // `launchd` is PID 1 and runs as root. Every Mac has it, and no unprivileged process
        // may read its descriptors.
        let launchd = RunningProcess(
            identity: ProcessIdentity(pid: 1, startedAt: Date(timeIntervalSince1970: 1)),
            parentID: 0, name: "launchd",
            executableURL: URL(fileURLWithPath: "/sbin/launchd"), classification: .unknown)
        let reading = OpenFileInspector().read(launchd)
        XCTAssertNil(reading.descriptors.value,
                     "A root process holds files open. Reporting none would be inventing an answer.")
        XCTAssertEqual(reading.descriptors.absence?.reason, .accessRestricted)
    }

    func testAProcessThatHasExitedIsUnavailableAgainstTheRealKernel() throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sleep")
        task.arguments = ["0.05"]
        try task.run()
        let pid = task.processIdentifier
        task.waitUntilExit()
        // Give the kernel a moment to finish reaping it.
        Thread.sleep(forTimeInterval: 0.3)

        let gone = RunningProcess(
            identity: ProcessIdentity(pid: pid, startedAt: Date()),
            parentID: getpid(), name: "sleep",
            executableURL: URL(fileURLWithPath: "/bin/sleep"), classification: .unknown)
        let reading = OpenFileInspector().read(gone)
        XCTAssertNil(reading.descriptors.value)
        XCTAssertEqual(reading.descriptors.absence?.reason, .unavailable)
    }

    // MARK: Several processes

    func testOneRefusedProcessDoesNotCostTheOthersTheirAnswers() throws {
        var inspector = OpenFileInspector()
        inspector.listDescriptors = { pid, _ in
            pid == 1 ? .failed(code: EPERM)
                     : .listed([ListedDescriptor(descriptor: 3, type: UInt32(PROX_FDTYPE_VNODE))])
        }
        inspector.describeVnode = { _, _ in Self.vnode() }

        let readings = try inspector.readings(for: [
            process(pid: 1, name: "Restricted Helper"),
            process(pid: 2, name: "Readable Helper"),
        ])
        XCTAssertEqual(readings.count, 2)
        XCTAssertEqual(readings[0].descriptors.absence?.reason, .accessRestricted)
        XCTAssertEqual(readings[1].descriptors.value?.count, 1,
                       "The readings stand on their own; one refusal is one process's answer.")
    }

    /// Failures are answered with determinations, not with prose. Whoever presents them writes
    /// the sentence; the engine records the reason.
    func testFailuresAreDeterminationsRatherThanSentences() throws {
        let readings = try inspector(listing: .failed(code: EPERM))
            .readings(for: [process(pid: 1), process(pid: 2)])
        for reading in readings {
            let absence = try XCTUnwrap(reading.descriptors.absence)
            XCTAssertEqual(absence.reason, .accessRestricted)
            XCTAssertFalse(absence.explanation.isEmpty)
        }
        let snapshot = OpenFileSnapshot(
            applicationURL: URL(fileURLWithPath: "/Applications/Example.app"),
            readings: readings, startedAt: Date(), completedAt: Date())
        XCTAssertEqual(snapshot.absentReadings.count, 2)
        XCTAssertEqual(snapshot.coverage.extent, .none)
    }
}
