import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The application level: what was observed across several processes, and how much of the
/// application that actually is.
///
/// Most of these are about the two things the aggregate must not do — claim completeness it does
/// not have, and throw away observations it does have.
final class OpenFileAggregationTests: XCTestCase {
    // MARK: Fixtures

    private static func identity(_ pid: pid_t, started: TimeInterval = 1_000) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: started))
    }

    private static func descriptor(pid: pid_t, fd: Int32, path: String, device: UInt32 = 1,
                                   inode: UInt64 = 100, kind: VnodeKind = .regularFile,
                                   size: Int64? = 4_096, links: UInt16 = 1) -> OpenFileDescriptor {
        OpenFileDescriptor(
            process: identity(pid), descriptor: fd, path: path, isPathComplete: true, kind: kind,
            object: FileObjectIdentity(deviceID: device, inode: inode), linkCount: links,
            sizeBytes: size, access: OpenFileInspector.accessMode(0x1), observedAt: Date())
    }

    private static func known(_ descriptors: [OpenFileDescriptor], pid: pid_t,
                              name: String, component: String? = nil,
                              sockets: Int = 0, volatile: Int = 0,
                              unnamed: Int = 0) -> ProcessFileReading {
        let confidence = Confidence.observed("Read for the test.", by: .openFiles)
        return ProcessFileReading(
            process: identity(pid), processName: name, component: component,
            descriptors: .known(descriptors, confidence),
            listedDescriptorCount: descriptors.count + sockets, socketDescriptorCount: sockets,
            volatileDescriptorCount: volatile, unnamedDescriptorCount: unnamed, observedAt: Date())
    }

    private static func absent(_ absence: Absence, pid: pid_t, name: String) -> ProcessFileReading {
        ProcessFileReading(process: identity(pid), processName: name, component: nil,
                           descriptors: .absent(absence), observedAt: Date())
    }

    private func snapshot(_ readings: [ProcessFileReading]) -> OpenFileSnapshot {
        OpenFileSnapshot(applicationURL: URL(fileURLWithPath: "/Applications/Example.app"),
                         readings: readings, startedAt: Date(), completedAt: Date())
    }

    private static let restricted = Absence.accessRestricted(because: "A test refusal.")
    private static let exited = Absence.unavailable(because: "The process exited during the test.")
    private static let undetermined = Absence.unknown(because: "Everything closed mid-read.")
    private static let unreadable = Absence.unreadable(because: "The read failed.")

    // MARK: Process identity

    func testEveryProcessIdentityInThePopulationSurvivesIntoTheSnapshot() {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/a", inode: 1)], pid: 10, name: "Main"),
            Self.known([Self.descriptor(pid: 11, fd: 3, path: "/tmp/b", inode: 2)], pid: 11, name: "Renderer"),
            Self.absent(Self.restricted, pid: 12, name: "Helper"),
        ])
        XCTAssertEqual(Set(snapshot.readings.map(\.process)),
                       [Self.identity(10), Self.identity(11), Self.identity(12)])
    }

    /// Electron applications run many helpers under one name. Aggregating by name would fold
    /// them into one process and lose most of the application.
    func testProcessesSharingANameStayDistinct() {
        let readings = (20...22).map { pid in
            Self.known([Self.descriptor(pid: pid_t(pid), fd: 3, path: "/tmp/\(pid)",
                                        inode: UInt64(pid))],
                       pid: pid_t(pid), name: "Electron Helper")
        }
        let snapshot = snapshot(readings)
        XCTAssertEqual(snapshot.readings.count, 3)
        XCTAssertEqual(Set(snapshot.readings.map(\.process)).count, 3,
                       "Three identities, one name. The name is presentation.")
        XCTAssertEqual(snapshot.coverage.discoveredProcessCount, 3)
        XCTAssertEqual(snapshot.descriptorCount, 3)
    }

    func testComponentAttributionIsCarriedThroughRatherThanRecomputed() {
        let snapshot = snapshot([
            Self.known([], pid: 10, name: "Main", component: "Contents/MacOS/Example"),
        ])
        XCTAssertEqual(snapshot.readings.first?.component, "Contents/MacOS/Example")
    }

    // MARK: Coverage

    func testAllProcessesAnsweringIsCompleteCoverage() {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/a", inode: 1)], pid: 10, name: "Main"),
            Self.known([Self.descriptor(pid: 11, fd: 3, path: "/tmp/b", inode: 2)], pid: 11, name: "Renderer"),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .complete)
        XCTAssertTrue(snapshot.coverage.isComplete)
        XCTAssertEqual(snapshot.coverage.inspectedProcessCount, 2)
        XCTAssertEqual(snapshot.coverage.uninspectedProcessCount, 0)
    }

    /// The one case where an application-level "nothing is open" is a real answer.
    func testEveryProcessKnownEmptyIsCompleteAndEmpty() {
        let snapshot = snapshot([
            Self.known([], pid: 10, name: "Main"),
            Self.known([], pid: 11, name: "Helper"),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .complete)
        XCTAssertEqual(snapshot.descriptorCount, 0)
        XCTAssertEqual(snapshot.objectCount, 0)
        XCTAssertTrue(snapshot.hasRunningProcesses)
        XCTAssertTrue(snapshot.absentReadings.isEmpty,
                      "Nothing is absent here. Every process answered, and the answer was none.")
    }

    func testARestrictedProcessMakesCoveragePartialWithoutLosingWhatWasRead() {
        let descriptors = (0..<40).map {
            Self.descriptor(pid: 10, fd: Int32(3 + $0), path: "/tmp/\($0)", inode: UInt64($0))
        }
        let snapshot = snapshot([
            Self.known(descriptors, pid: 10, name: "Main"),
            Self.absent(Self.restricted, pid: 11, name: "Privileged Helper"),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .partial)
        XCTAssertEqual(snapshot.descriptorCount, 40,
                       "Forty real observations are not discarded because a forty-first was refused.")
        XCTAssertEqual(snapshot.coverage.restrictedProcessCount, 1)
        XCTAssertEqual(snapshot.restrictedProcessNames, ["Privileged Helper"])
    }

    func testAnExitedProcessMakesCoveragePartial() {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/a")], pid: 10, name: "Main"),
            Self.absent(Self.exited, pid: 11, name: "Updater"),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .partial)
        XCTAssertEqual(snapshot.coverage.exitedProcessCount, 1)
        XCTAssertEqual(snapshot.coverage.restrictedProcessCount, 0)
    }

    func testAProcessWhoseDescriptorsAllRacedAwayIsNotCountedAsInspected() {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/a")], pid: 10, name: "Main"),
            Self.absent(Self.undetermined, pid: 11, name: "Busy Helper"),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .partial)
        XCTAssertEqual(snapshot.coverage.undeterminedProcessCount, 1)
        XCTAssertEqual(snapshot.coverage.inspectedProcessCount, 1)
    }

    func testNoProcessAnsweringIsNoCoverageRatherThanAnEmptyAnswer() {
        let snapshot = snapshot([
            Self.absent(Self.restricted, pid: 10, name: "A"),
            Self.absent(Self.exited, pid: 11, name: "B"),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .none)
        XCTAssertEqual(snapshot.coverage.inspectedProcessCount, 0)
        XCTAssertTrue(snapshot.hasRunningProcesses,
                      "There were processes. None of them answered, which is not the same as there being none.")
    }

    /// The denominator has to include a process that exited, or an inspection that lost one
    /// reports perfect coverage of a smaller application.
    func testAnExitedProcessStaysInTheDenominator() {
        let snapshot = snapshot([
            Self.known([], pid: 10, name: "Main"),
            Self.known([], pid: 11, name: "Renderer"),
            Self.absent(Self.exited, pid: 12, name: "Updater"),
        ])
        XCTAssertEqual(snapshot.coverage.discoveredProcessCount, 3)
        XCTAssertEqual(snapshot.coverage.inspectedProcessCount, 2)
        XCTAssertFalse(snapshot.coverage.isComplete,
                       "Two of three is not complete, however cleanly the two answered.")
        XCTAssertTrue(snapshot.coverage.summary.contains("2 of 3"))
    }

    // MARK: Several reasons

    /// No dominant absence is chosen. Three processes failing three ways is three facts, and
    /// the only application-level statement supported is how many answered.
    func testSeveralDifferentAbsenceReasonsAreAllPreserved() {
        let snapshot = snapshot([
            Self.absent(Self.restricted, pid: 10, name: "A"),
            Self.absent(Self.exited, pid: 11, name: "B"),
            Self.absent(Self.unreadable, pid: 12, name: "C"),
        ])
        let reasons = snapshot.absentReadings.compactMap { $0.descriptors.absence?.reason }
        XCTAssertEqual(Set(reasons), [.accessRestricted, .unavailable, .unreadable])
        XCTAssertEqual(snapshot.coverage.restrictedProcessCount, 1)
        XCTAssertEqual(snapshot.coverage.exitedProcessCount, 1)
        XCTAssertEqual(snapshot.coverage.undeterminedProcessCount, 1)
    }

    func testEachAbsenceStaysAttachedToItsOwnProcess() throws {
        let snapshot = snapshot([
            Self.absent(Self.restricted, pid: 10, name: "Restricted One"),
            Self.absent(Self.exited, pid: 11, name: "Departed One"),
        ])
        let restricted = try XCTUnwrap(snapshot.reading(Self.identity(10)))
        XCTAssertEqual(restricted.descriptors.absence?.reason, .accessRestricted)
        let departed = try XCTUnwrap(snapshot.reading(Self.identity(11)))
        XCTAssertEqual(departed.descriptors.absence?.reason, .unavailable)
    }

    // MARK: Descriptors and filesystem objects

    func testTwoProcessesOnOneFileAreOneObjectAndTwoDescriptors() throws {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 12, path: "/tmp/database.sqlite", inode: 500)],
                       pid: 10, name: "Main"),
            Self.known([Self.descriptor(pid: 11, fd: 9, path: "/tmp/database.sqlite", inode: 500)],
                       pid: 11, name: "Renderer"),
        ])
        XCTAssertEqual(snapshot.descriptorCount, 2)
        XCTAssertEqual(snapshot.objectCount, 1)
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertEqual(record.descriptorCount, 2)
        XCTAssertEqual(record.processCount, 2)
        XCTAssertEqual(Set(record.processes), [Self.identity(10), Self.identity(11)])
    }

    func testOneProcessHoldingOneFileTwiceKeepsBothDescriptors() throws {
        let snapshot = snapshot([
            Self.known([
                Self.descriptor(pid: 10, fd: 12, path: "/tmp/database.sqlite", inode: 500),
                Self.descriptor(pid: 10, fd: 18, path: "/tmp/database.sqlite", inode: 500),
            ], pid: 10, name: "Main"),
        ])
        XCTAssertEqual(snapshot.descriptorCount, 2,
                       "A file opened twice is open twice. Collapsing that discards an observation.")
        XCTAssertEqual(snapshot.objectCount, 1)
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertEqual(record.descriptors.map(\.descriptor), [12, 18])
        XCTAssertEqual(record.processCount, 1)
    }

    func testTheDescriptorCountAndTheObjectCountAreDifferentNumbers() {
        let snapshot = snapshot([
            Self.known([
                Self.descriptor(pid: 10, fd: 12, path: "/tmp/database.sqlite", inode: 500),
                Self.descriptor(pid: 10, fd: 18, path: "/tmp/database.sqlite", inode: 500),
            ], pid: 10, name: "Main"),
            Self.known([Self.descriptor(pid: 11, fd: 9, path: "/tmp/database.sqlite", inode: 500)],
                       pid: 11, name: "Renderer"),
        ])
        XCTAssertEqual(snapshot.descriptorCount, 3)
        XCTAssertEqual(snapshot.objectCount, 1)
    }

    // MARK: Filesystem identity

    func testTheSameDeviceAndInodeIsOneObject() {
        let snapshot = snapshot([
            Self.known([
                Self.descriptor(pid: 10, fd: 3, path: "/tmp/one", device: 7, inode: 42),
                Self.descriptor(pid: 10, fd: 4, path: "/tmp/one", device: 7, inode: 42),
            ], pid: 10, name: "Main"),
        ])
        XCTAssertEqual(snapshot.objectCount, 1)
    }

    /// The same path on two volumes is two files. A path-keyed aggregate would merge them.
    func testTheSamePathOnDifferentDevicesDoesNotMerge() {
        let snapshot = snapshot([
            Self.known([
                Self.descriptor(pid: 10, fd: 3, path: "/Volumes/a/notes.txt", device: 1, inode: 9),
                Self.descriptor(pid: 10, fd: 4, path: "/Volumes/a/notes.txt", device: 2, inode: 9),
            ], pid: 10, name: "Main"),
        ])
        XCTAssertEqual(snapshot.objectCount, 2, "Same name, different volume, different file.")
    }

    func testTheSameInodeOnDifferentDevicesDoesNotMerge() {
        let snapshot = snapshot([
            Self.known([
                Self.descriptor(pid: 10, fd: 3, path: "/a", device: 1, inode: 42),
                Self.descriptor(pid: 10, fd: 4, path: "/b", device: 2, inode: 42),
            ], pid: 10, name: "Main"),
        ])
        XCTAssertEqual(snapshot.objectCount, 2)
    }

    /// Hard links: one object, two names, and neither name is the wrong one.
    func testTwoPathsForOneObjectAreBothKept() throws {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/original.db", inode: 77)],
                       pid: 10, name: "Main"),
            Self.known([Self.descriptor(pid: 11, fd: 3, path: "/tmp/hardlink.db", inode: 77)],
                       pid: 11, name: "Helper"),
        ])
        XCTAssertEqual(snapshot.objectCount, 1)
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertEqual(record.observedPaths.map(\.path).sorted(), ["/tmp/hardlink.db", "/tmp/original.db"])
        XCTAssertTrue(record.observedPaths.map(\.path).contains(record.displayPath),
                      "The shown path is one of the observed ones, not a fourth invention.")
    }

    func testPathIsNotUsedAsTheAggregationKey() {
        // Two different objects that happen to carry the same reported path, which is what a
        // rename between two readings looks like.
        let snapshot = snapshot([
            Self.known([
                Self.descriptor(pid: 10, fd: 3, path: "/tmp/same-name", inode: 1),
                Self.descriptor(pid: 10, fd: 4, path: "/tmp/same-name", inode: 2),
            ], pid: 10, name: "Main"),
        ])
        XCTAssertEqual(snapshot.objectCount, 2)
    }

    func testADeletedButOpenObjectKeepsTheNameTheKernelReported() throws {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/removed.db", inode: 9, links: 0)],
                       pid: 10, name: "Main"),
        ])
        let record = try XCTUnwrap(snapshot.objects.first)
        XCTAssertTrue(record.isDeletedButOpen)
        XCTAssertEqual(record.observedPaths.map(\.path), ["/tmp/removed.db"])
        XCTAssertEqual(record.object.inode, 9,
                       "The object is identified by inode. That it no longer has a directory entry does not change which object it is.")
    }

    // MARK: Aggregated counts

    func testSocketVolatileAndUnnamedCountsAreSummedAcrossProcesses() {
        let snapshot = snapshot([
            Self.known([], pid: 10, name: "Main", sockets: 4, volatile: 1, unnamed: 2),
            Self.known([], pid: 11, name: "Helper", sockets: 6, volatile: 3, unnamed: 3),
        ])
        XCTAssertEqual(snapshot.socketDescriptorCount, 10,
                       "Sockets belong to another pane, which is not the same as not existing.")
        XCTAssertEqual(snapshot.volatileDescriptorCount, 4)
        XCTAssertEqual(snapshot.unnamedDescriptorCount, 5)
    }

    /// A descriptor closing mid-read is observation quality, not a lost process.
    func testAProcessThatLostOneDescriptorIsStillFullyInspected() {
        let snapshot = snapshot([
            Self.known((0..<19).map {
                Self.descriptor(pid: 10, fd: Int32(3 + $0), path: "/tmp/\($0)", inode: UInt64($0))
            }, pid: 10, name: "Main", volatile: 1),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .complete)
        XCTAssertEqual(snapshot.descriptorCount, 19)
        XCTAssertEqual(snapshot.volatileDescriptorCount, 1)
    }

    // MARK: Confidence is not coverage

    func testPartialCoverageDoesNotWeakenTheConfidenceOfWhatWasObserved() throws {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/a")], pid: 10, name: "Main"),
            Self.absent(Self.restricted, pid: 11, name: "A"),
            Self.absent(Self.restricted, pid: 12, name: "B"),
            Self.absent(Self.restricted, pid: 13, name: "C"),
        ])
        XCTAssertEqual(snapshot.coverage.extent, .partial)
        let reading = try XCTUnwrap(snapshot.reading(Self.identity(10)))
        XCTAssertEqual(reading.descriptors.confidence?.level, .confirmed,
                       "One process in four answered, and what it said is exactly as certain as before.")
    }

    func testTheSnapshotSaysWhatItIsAPictureOf() {
        let complete = snapshot([Self.known([], pid: 10, name: "Main")])
        XCTAssertTrue(complete.coverage.summary.contains("inspected"))
        let partial = snapshot([
            Self.known([], pid: 10, name: "Main"),
            Self.absent(Self.restricted, pid: 11, name: "Helper"),
        ])
        XCTAssertTrue(partial.coverage.summary.contains("not everything the application has open"),
                      "A partial reading must not be described as what the application has open.")
    }

    // MARK: No runtime subject

    func testAnApplicationWithNoRunningProcessIsNotAnEmptyObservation() {
        let snapshot = OpenFileSnapshot(
            applicationURL: URL(fileURLWithPath: "/Applications/Example.app"),
            readings: [], startedAt: Date(), completedAt: Date())
        XCTAssertFalse(snapshot.hasRunningProcesses,
                       "There was nothing to ask. That is not the same as asking and hearing none.")
        XCTAssertTrue(snapshot.readings.isEmpty,
                      "No per-process absence is manufactured for an application that is not running.")
        XCTAssertEqual(snapshot.coverage.discoveredProcessCount, 0)
        XCTAssertTrue(snapshot.coverage.summary.contains("No running process"))
    }

    // MARK: Determinism

    func testTheSnapshotIsTheSameWhateverOrderTheReadingsArriveIn() {
        let readings = [
            Self.known([Self.descriptor(pid: 12, fd: 3, path: "/tmp/c", inode: 3)], pid: 12, name: "Zebra"),
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/a", inode: 1)], pid: 10, name: "Alpha"),
            Self.known([Self.descriptor(pid: 11, fd: 3, path: "/tmp/b", inode: 2)], pid: 11, name: "Mango"),
        ]
        let forwards = snapshot(readings)
        let backwards = snapshot(readings.reversed())
        XCTAssertEqual(forwards.readings.map(\.processName), backwards.readings.map(\.processName))
        XCTAssertEqual(forwards.descriptors.map(\.path), backwards.descriptors.map(\.path))
        XCTAssertEqual(forwards.objects.map(\.displayPath), backwards.objects.map(\.displayPath))
        XCTAssertEqual(forwards.readings.map(\.processName), ["Alpha", "Mango", "Zebra"])
    }

    func testProcessesSharingANameAreOrderedByIdentifier() {
        let snapshot = snapshot([
            Self.known([], pid: 31, name: "Electron Helper"),
            Self.known([], pid: 12, name: "Electron Helper"),
            Self.known([], pid: 22, name: "Electron Helper"),
        ])
        XCTAssertEqual(snapshot.readings.map(\.process.pid), [12, 22, 31])
    }

    // MARK: Population

    /// The population is whatever the process inspector handed over, and it does not change
    /// while the inspection runs. A helper that starts midway belongs to the next snapshot.
    func testOnlyTheProcessesGivenToTheInspectorAreInspected() throws {
        var inspector = OpenFileInspector()
        let asked = LockedBox<[pid_t]>([])
        inspector.listDescriptors = { pid, _ in
            asked.mutate { $0.append(pid) }
            return .listed([])
        }
        inspector.describeVnode = { _, _ in nil }

        let population = [
            RunningProcess(identity: Self.identity(10), parentID: 1, name: "Main",
                           executableURL: URL(fileURLWithPath: "/Applications/Example.app/Contents/MacOS/Example")),
            RunningProcess(identity: Self.identity(11), parentID: 10, name: "Helper",
                           executableURL: URL(fileURLWithPath: "/Applications/Example.app/Contents/MacOS/Helper")),
        ]
        let snapshot = try inspector.snapshot(for: population,
                                              bundleURL: URL(fileURLWithPath: "/Applications/Example.app"))
        XCTAssertEqual(asked.value.sorted(), [10, 11],
                       "No process outside the given population is discovered or asked.")
        XCTAssertEqual(snapshot.coverage.discoveredProcessCount, 2)
    }

    func testTheInspectionWindowIsBoundedRatherThanClaimingAnInstant() throws {
        let inspector = OpenFileInspector()
        let population = [RunningProcess(identity: ProcessIdentity(pid: getpid(), startedAt: Date()),
                                         parentID: getppid(), name: "tests",
                                         executableURL: URL(fileURLWithPath: "/usr/bin/true"))]
        let snapshot = try inspector.snapshot(for: population,
                                              bundleURL: URL(fileURLWithPath: "/Applications/Example.app"))
        XCTAssertLessThanOrEqual(snapshot.startedAt, snapshot.completedAt)
        for reading in snapshot.readings {
            XCTAssertGreaterThanOrEqual(reading.observedAt, snapshot.startedAt)
            XCTAssertLessThanOrEqual(reading.observedAt, snapshot.completedAt)
        }
    }

    // MARK: Absences reach the reader as structure

    /// What the compatibility projection used to flatten into sentences is now read straight
    /// off the readings, where each absence is still attached to the process it is about.
    func testARestrictedProcessIsCarriedAsAnAbsenceBesideTheObservations() throws {
        let snapshot = snapshot([
            Self.known([Self.descriptor(pid: 10, fd: 3, path: "/tmp/outside.db", inode: 1)],
                       pid: 10, name: "Main"),
            Self.absent(Self.restricted, pid: 11, name: "Privileged Helper"),
        ])
        XCTAssertEqual(snapshot.objects.map(\.displayPath), ["/tmp/outside.db"])
        XCTAssertEqual(snapshot.restrictedProcessNames, ["Privileged Helper"])
        let refused = try XCTUnwrap(snapshot.absentReadings.first)
        XCTAssertEqual(refused.descriptors.absence?.reason, .accessRestricted)
        XCTAssertEqual(snapshot.coverage.restrictedProcessCount, 1)
    }

    func testAnExitedProcessIsCountedWithoutBecomingANotice() throws {
        let snapshot = snapshot([
            Self.known([], pid: 10, name: "Main"),
            Self.absent(Self.exited, pid: 11, name: "Updater"),
        ])
        XCTAssertTrue(snapshot.restrictedProcessNames.isEmpty,
                      "Churn is not a permission problem.")
        XCTAssertEqual(snapshot.coverage.exitedProcessCount, 1,
                       "And it is not lost: coverage still counts it.")
        XCTAssertEqual(snapshot.absentReadings.first?.descriptors.absence?.reason, .unavailable)
    }
}

/// A box a `@Sendable` closure may write to. Small enough not to be worth a dependency, and
/// scoped to this file so it cannot become one.
final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) { storage = value }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func mutate(_ change: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&storage)
    }
}
