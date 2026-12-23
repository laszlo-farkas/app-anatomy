import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// What the Open Files pane arranges, and — more often — what it refuses to say.
///
/// The wording lives in the presentation model precisely so that it can be tested here. A view
/// cannot be, and every sentence this feature puts on screen is one careless edit away from
/// claiming that opening a file is owning it or that opening for writing is writing.
final class OpenFilesPresentationTests: XCTestCase {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.canonicalPath
    private let application = URL(fileURLWithPath: "/Applications/Fixture.app")

    // MARK: Fixtures

    private func identity(_ pid: pid_t) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: 1_000))
    }

    private func descriptor(pid: pid_t, fd: Int32, path: String, device: UInt32 = 1,
                            inode: UInt64 = 100, kind: VnodeKind = .regularFile,
                            flags: UInt32 = 0x1, links: UInt16 = 1) -> OpenFileDescriptor {
        OpenFileDescriptor(
            process: identity(pid), descriptor: fd, path: path, isPathComplete: true, kind: kind,
            object: FileObjectIdentity(deviceID: device, inode: inode), linkCount: links,
            sizeBytes: kind == .regularFile ? 2_048 : nil,
            access: OpenFileInspector.accessMode(flags), observedAt: Date())
    }

    private func reading(_ descriptors: [OpenFileDescriptor], pid: pid_t, name: String,
                         component: String? = nil, sockets: Int = 0, volatile: Int = 0,
                         unnamed: Int = 0) -> ProcessFileReading {
        ProcessFileReading(
            process: identity(pid), processName: name, component: component,
            descriptors: .known(descriptors, .observed("Read for the test.", by: .openFiles)),
            listedDescriptorCount: descriptors.count + sockets, socketDescriptorCount: sockets,
            volatileDescriptorCount: volatile, unnamedDescriptorCount: unnamed, observedAt: Date())
    }

    private func absent(_ absence: Absence, pid: pid_t, name: String) -> ProcessFileReading {
        ProcessFileReading(process: identity(pid), processName: name, component: nil,
                           descriptors: .absent(absence), observedAt: Date())
    }

    private func snapshot(_ readings: [ProcessFileReading]) -> OpenFileSnapshot {
        OpenFileSnapshot(applicationURL: application, readings: readings,
                         startedAt: Date(), completedAt: Date())
    }

    private func present(_ readings: [ProcessFileReading], hasSampled: Bool = true,
                         search: String = "") -> OpenFilesPresentation {
        OpenFilesPresentation(snapshot: snapshot(readings), hasSampled: hasSampled,
                              searchText: search)
    }

    private func inHome(_ tail: String) -> String { "\(Self.home)/\(tail)" }

    /// Where a phrase appears in a sentence, as offsets from the start.
    private static func occurrences(of phrase: String, in sentence: String) -> [Int] {
        var found: [Int] = []
        var searchStart = sentence.startIndex
        while let range = sentence.range(of: phrase, range: searchStart..<sentence.endIndex) {
            found.append(sentence.distance(from: sentence.startIndex, to: range.lowerBound))
            searchStart = range.upperBound
        }
        return found
    }

    /// Whether an ownership phrase is being denied rather than asserted. The negation has to be
    /// close to it: "not that it belongs to" denies, and a "not" two sentences earlier does not.
    private static func isDenied(at offset: Int, in sentence: String) -> Bool {
        let start = sentence.index(sentence.startIndex, offsetBy: max(0, offset - 40))
        let end = sentence.index(sentence.startIndex, offsetBy: offset)
        let preceding = String(sentence[start..<end])
        return ["not ", "never ", "none of", "no "].contains { preceding.contains($0) }
    }

    // MARK: Grouping

    func testObjectsAreGroupedByWhereTheyAre() throws {
        let model = present([reading([
            descriptor(pid: 10, fd: 3, path: inHome("Documents/report.pdf"), inode: 1),
            descriptor(pid: 10, fd: 4, path: inHome("Library/Application Support/Fixture/db"), inode: 2),
            descriptor(pid: 10, fd: 5, path: "/private/tmp/scratch", inode: 3),
        ], pid: 10, name: "Fixture")])
        XCTAssertEqual(model.groups.map(\.relationship),
                       [.userFile, .applicationSupport, .temporary])
        XCTAssertEqual(model.groups.map(\.count), [1, 1, 1])
    }

    /// A person's own files come first; the machine's plumbing comes last.
    func testGroupOrderPutsTheInterestingPlacesFirst() {
        let order = OpenFilesPresentation.groupOrder
        XCTAssertEqual(order.first, .userFile)
        XCTAssertLessThan(try! XCTUnwrap(order.firstIndex(of: .applicationSupport)),
                          try! XCTUnwrap(order.firstIndex(of: .temporary)))
        XCTAssertLessThan(try! XCTUnwrap(order.firstIndex(of: .temporary)),
                          try! XCTUnwrap(order.firstIndex(of: .systemResource)))
        XCTAssertEqual(order.last, .unknown)
        XCTAssertEqual(Set(order), Set(FileRelationship.allCases),
                       "Every relationship has a place in the order, so nothing can fall out of the list.")
    }

    func testOnlyGroupsWithSomethingInThemAppear() {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/x")],
                                     pid: 10, name: "Fixture")])
        XCTAssertEqual(model.groups.map(\.relationship), [.temporary])
    }

    /// The noisy places start closed. They are not filtered out, and the heading carries the
    /// count so a reader knows what is behind it.
    func testTheNoisyGroupsStartCollapsedButKeepTheirCounts() throws {
        var descriptors = (0..<135).map {
            descriptor(pid: 10, fd: Int32(100 + $0), path: "/private/var/folders/x/t\($0)",
                       inode: UInt64(1_000 + $0))
        }
        descriptors.append(descriptor(pid: 10, fd: 3, path: inHome("Documents/a.pdf"), inode: 1))
        let model = present([reading(descriptors, pid: 10, name: "Fixture")])

        let temporary = try XCTUnwrap(model.groups.first { $0.relationship == .temporary })
        XCTAssertTrue(temporary.isCollapsedByDefault)
        XCTAssertEqual(temporary.count, 135, "Collapsed, and the count is still the truth.")
        let user = try XCTUnwrap(model.groups.first { $0.relationship == .userFile })
        XCTAssertFalse(user.isCollapsedByDefault)
    }

    func testSystemResourcesStartCollapsedAndUserFilesDoNot() {
        let model = present([reading([
            descriptor(pid: 10, fd: 3, path: "/usr/lib/libSystem.dylib", inode: 1),
            descriptor(pid: 10, fd: 4, path: inHome("Pictures/a.jpg"), inode: 2),
        ], pid: 10, name: "Fixture")])
        for group in model.groups {
            XCTAssertEqual(group.isCollapsedByDefault, group.relationship == .systemResource)
        }
    }

    func testAnObjectWithSeveralPathsAppearsOnceAndKeepsThemAll() throws {
        let model = present([
            reading([descriptor(pid: 10, fd: 3, path: inHome("Documents/notes.db"), inode: 900)],
                    pid: 10, name: "Fixture"),
            reading([descriptor(pid: 11, fd: 4,
                                path: inHome("Library/Application Support/Fixture/notes.db"),
                                inode: 900)], pid: 11, name: "Fixture Helper"),
        ])
        XCTAssertEqual(model.objectCount, 1)
        XCTAssertEqual(model.groups.count, 1, "One object is listed once, not once per name.")
        let record = try XCTUnwrap(model.groups.first?.objects.first)
        XCTAssertEqual(record.observedPaths.count, 2, "Both names are there to be read.")
        XCTAssertEqual(Set(record.relationships), [.userFile, .applicationSupport])
    }

    // MARK: Summary wording

    func testTheSummaryDescribesAnObservationRatherThanTheApplication() {
        let model = present([reading([
            descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1),
            descriptor(pid: 10, fd: 4, path: "/private/tmp/b", inode: 2),
        ], pid: 10, name: "Fixture")])
        XCTAssertEqual(model.summary,
                       "2 filesystem objects observed open across 1 inspected process")
        XCTAssertFalse(model.summary.contains("files opened by"),
                       "A snapshot is not a record of what the application opened.")
    }

    func testTheSummaryIsGrammaticalForOne() {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                     pid: 10, name: "Fixture")])
        XCTAssertEqual(model.summary,
                       "1 filesystem object observed open across 1 inspected process")
    }

    /// The pane may not describe itself as a moment, even at full coverage.
    func testTheSamplingExplanationDeniesBothHistoryAndSimultaneity() {
        let model = present([reading([], pid: 10, name: "Fixture")])
        XCTAssertTrue(model.samplingExplanation.contains("not a record of everything"))
        XCTAssertTrue(model.samplingExplanation.contains("one after another"))
    }

    // MARK: States

    func testTheFourEmptyStatesAreFourDifferentAnswers() {
        let awaiting = OpenFilesPresentation(snapshot: .empty, hasSampled: false)
        XCTAssertEqual(awaiting.state, .awaitingFirstSample)
        XCTAssertNil(awaiting.emptyMessage)

        let notRunning = OpenFilesPresentation(snapshot: snapshot([]), hasSampled: true)
        XCTAssertEqual(notRunning.state, .notRunning)

        let nothingObserved = present([reading([], pid: 10, name: "Fixture")])
        XCTAssertEqual(nothingObserved.state, .nothingObserved)

        let nothingInspected = present([absent(.accessRestricted(because: "Refused."),
                                               pid: 10, name: "Fixture")])
        XCTAssertEqual(nothingInspected.state, .nothingInspected)

        let messages = [notRunning, nothingObserved, nothingInspected].compactMap(\.emptyMessage)
        XCTAssertEqual(Set(messages).count, 3, "Three situations, three sentences.")
    }

    func testNotRunningDoesNotSayThereAreNoOpenFiles() throws {
        let model = OpenFilesPresentation(snapshot: snapshot([]), hasSampled: true)
        let message = try XCTUnwrap(model.emptyMessage)
        XCTAssertTrue(message.contains("not currently running"))
        XCTAssertFalse(message.lowercased().contains("no open files"),
                       "Nothing was asked. That is not the same as the answer being none.")
    }

    /// The one case where the pane is entitled to say there are none.
    func testATrueEmptyIsStatedAsAnAnswer() throws {
        let model = present([reading([], pid: 10, name: "Fixture"),
                             reading([], pid: 11, name: "Fixture Helper")])
        XCTAssertEqual(model.state, .nothingObserved)
        XCTAssertEqual(model.coverage.extent, .complete)
        XCTAssertEqual(try XCTUnwrap(model.emptyMessage),
                       "No filesystem object was observed open in the inspected processes.")
    }

    func testZeroCoverageIsNotAnEmptyResult() throws {
        let model = present([
            absent(.accessRestricted(because: "Refused."), pid: 10, name: "A"),
            absent(.unavailable(because: "Exited."), pid: 11, name: "B"),
        ])
        XCTAssertEqual(model.state, .nothingInspected)
        let message = try XCTUnwrap(model.emptyMessage)
        XCTAssertTrue(message.hasPrefix("None of this application's running processes could be inspected."))
        XCTAssertFalse(message.lowercased().contains("no filesystem object"),
                       "Nothing was established. That is not the same as there being none.")
        XCTAssertEqual(model.absentReadings.count, 2,
                       "The reasons are shown rather than summarised into nothing.")
    }

    // MARK: Coverage

    func testPartialCoverageKeepsEveryObservationVisible() {
        let descriptors = (0..<40).map {
            descriptor(pid: 10, fd: Int32(3 + $0), path: "/private/tmp/f\($0)", inode: UInt64($0))
        }
        let model = present([
            reading(descriptors, pid: 10, name: "Fixture"),
            absent(.accessRestricted(because: "Refused."), pid: 11, name: "Privileged Helper"),
        ])
        XCTAssertEqual(model.state, .observed)
        XCTAssertEqual(model.objectCount, 40, "Nothing is hidden behind the warning.")
        XCTAssertEqual(model.coverage.extent, .partial)
        XCTAssertTrue(model.coverage.summary.contains("1 of 2"))
        XCTAssertEqual(model.absentReadings.count, 1)
    }

    func testAnExitedProcessIsShownAsAReasonRatherThanAFailure() throws {
        let model = present([
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")], pid: 10, name: "Fixture"),
            absent(.unavailable(because: "The process exited before its open files could be read."),
                   pid: 11, name: "Updater"),
        ])
        let reading = try XCTUnwrap(model.absentReadings.first)
        let absence = try XCTUnwrap(reading.descriptors.absence)
        XCTAssertEqual(absence.reason, .unavailable)
        XCTAssertNil(absence.remediation, "There is nothing for the reader to do about it.")
        XCTAssertEqual(model.state, .observed)
    }

    // MARK: Wording that must never become a claim

    func testAccessModeWordingDescribesTheOpeningRatherThanAnyActivity() {
        XCTAssertEqual(OpenFileAccessMode.read.openedDescription, "Opened for reading")
        XCTAssertEqual(OpenFileAccessMode.write.openedDescription, "Opened for writing")
        XCTAssertEqual(OpenFileAccessMode.readWrite.openedDescription,
                       "Opened for reading and writing")
        for mode in OpenFileAccessMode.allCases {
            let words = mode.openedDescription.lowercased()
            XCTAssertFalse(words.contains("wrote"), "\(mode) claims an activity.")
            XCTAssertFalse(words.contains("read the"), "\(mode) claims an activity.")
            XCTAssertFalse(words.contains("modified"), "\(mode) claims an activity.")
            XCTAssertTrue(words.hasPrefix("opened for"))
        }
    }

    /// Every sentence this pane can produce, checked for ownership language in one place.
    func testNoWordingInThePaneClaimsOwnership() {
        let model = present([
            reading([
                descriptor(pid: 10, fd: 3, path: inHome("Documents/contract.pdf"), inode: 1),
                descriptor(pid: 10, fd: 4, path: inHome("Library/Application Support/X/db"), inode: 2),
                descriptor(pid: 10, fd: 5, path: inHome("Library/Group Containers/g/db"), inode: 3),
                descriptor(pid: 10, fd: 6, path: "/Applications/Fixture.app/Contents/Resources/r",
                           inode: 4),
            ], pid: 10, name: "Fixture", sockets: 2, volatile: 1, unnamed: 1),
        ])
        var sentences: [String] = [model.summary, model.samplingExplanation,
                                   model.coverage.summary]
        sentences += [model.socketNotice, model.volatileNotice, model.unnamedNotice,
                      model.emptyMessage].compactMap { $0 }
        sentences += model.groups.map(\.title)
        sentences += FileRelationship.allCases.map(\.explanation)
        sentences += FileRelationship.allCases.map(\.rawValue)

        // The rule is not that the word "owns" may never appear — this pane's best sentences are
        // the ones that deny ownership, and "none of them owns one" is exactly right. The rule
        // is that ownership is never *asserted* from a path observation. So each occurrence has
        // to be a denial.
        let claims = ["owns", "owned by", "belongs to", "application data"]
        for sentence in sentences {
            for claim in claims {
                for occurrence in Self.occurrences(of: claim, in: sentence.lowercased()) {
                    XCTAssertTrue(Self.isDenied(at: occurrence, in: sentence.lowercased()),
                                  "“\(sentence)” asserts ownership (\(claim)).")
                }
            }
        }
        // And the denials are present where they matter most.
        XCTAssertTrue(FileRelationship.userFile.explanation
            .contains("not that it belongs to the application"))
        XCTAssertTrue(FileRelationship.systemResource.explanation.contains("none of them owns one"))
    }

    func testAUserFileIsPresentedAsALocationAndNotAsAWarning() throws {
        let model = present([reading([descriptor(pid: 10, fd: 3,
                                                 path: inHome("Documents/contract.pdf"))],
                                     pid: 10, name: "Fixture")])
        let group = try XCTUnwrap(model.groups.first)
        XCTAssertEqual(group.title, "User File")
        let explanation = FileRelationship.userFile.explanation
        XCTAssertTrue(explanation.contains("not that it belongs to the application"))
        for alarm in ["warning", "suspicious", "risk", "danger"] {
            XCTAssertFalse(explanation.lowercased().contains(alarm),
                           "An application opening somebody's file is ordinary.")
        }
    }

    func testDeletedButOpenIsNotDescribedAsMissingOrBroken() {
        XCTAssertTrue(FileRelationship.allCases.allSatisfy {
            !$0.explanation.lowercased().contains("broken")
        })
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/gone",
                                                 links: 0)], pid: 10, name: "Fixture")])
        let record = model.groups.first?.objects.first
        XCTAssertEqual(record?.isDeletedButOpen, true)
        XCTAssertEqual(record?.name, "gone", "Still a file, with the name the kernel reported.")
    }

    // MARK: Vnode kinds

    func testAUnixSocketFileIsNamedAsAFileRatherThanAConnection() {
        XCTAssertEqual(VnodeKind.socket.displayName, "Unix socket")
        XCTAssertEqual(VnodeKind.regularFile.displayName, "Regular file")
        XCTAssertEqual(VnodeKind.namedPipe.displayName, "Named pipe")
        for kind in VnodeKind.allCases {
            XCTAssertFalse(kind.displayName.lowercased().contains("connection"),
                           "\(kind) is a filesystem object, not a network connection.")
        }
    }

    // MARK: Boundaries and context

    func testSocketsPointAtTheNetworkInspectorOnlyWhenThereAreSome() throws {
        let none = present([reading([], pid: 10, name: "Fixture")])
        XCTAssertNil(none.socketNotice)
        XCTAssertNil(none.socketDestination, "No empty cross-link to an empty pane.")

        let some = present([reading([], pid: 10, name: "Fixture", sockets: 146)])
        XCTAssertEqual(some.socketDestination, .network)
        XCTAssertEqual(try XCTUnwrap(some.socketNotice),
                       "146 network socket descriptors are not listed here.")
    }

    func testVolatileDescriptorsAreDescribedAsChurnRatherThanAsAnError() throws {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                     pid: 10, name: "Fixture", volatile: 3)])
        let notice = try XCTUnwrap(model.volatileNotice)
        XCTAssertEqual(notice, "3 descriptors closed while the snapshot was being read.")
        for alarm in ["error", "fail", "warning"] {
            XCTAssertFalse(notice.lowercased().contains(alarm))
        }
    }

    func testUnnamedDescriptorsAreNotCalledUnknownFiles() throws {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                     pid: 10, name: "Fixture", unnamed: 2)])
        let notice = try XCTUnwrap(model.unnamedNotice)
        XCTAssertEqual(notice, "2 filesystem descriptors were observed without a usable path.")
        XCTAssertFalse(notice.contains("unknown files"),
                       "There is not enough to call them files at all.")
    }

    func testNoticesAreAbsentWhenTheirCountsAreZero() {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                     pid: 10, name: "Fixture")])
        XCTAssertNil(model.socketNotice)
        XCTAssertNil(model.volatileNotice)
        XCTAssertNil(model.unnamedNotice)
    }

    // MARK: Holders

    func testEveryDescriptorOfEveryProcessAppearsUnderTheObject() throws {
        let shared = "/private/tmp/database.sqlite"
        let model = present([
            reading([descriptor(pid: 10, fd: 12, path: shared, inode: 500),
                     descriptor(pid: 10, fd: 18, path: shared, inode: 500)],
                    pid: 10, name: "Fixture", component: "Contents/MacOS/Fixture"),
            reading([descriptor(pid: 11, fd: 9, path: shared, inode: 500, flags: 0x3)],
                    pid: 11, name: "Fixture Helper", component: "Contents/MacOS/Helper"),
        ])
        let record = try XCTUnwrap(model.groups.first?.objects.first)
        XCTAssertEqual(model.objectCount, 1, "One object, listed once.")
        let holders = model.holders(of: record)
        XCTAssertEqual(holders.count, 3, "Every descriptor observation is available.")
        XCTAssertEqual(holders.map(\.descriptor.descriptor), [12, 18, 9])
        XCTAssertEqual(holders.map(\.processName), ["Fixture", "Fixture", "Fixture Helper"])
        XCTAssertEqual(holders.last?.component, "Contents/MacOS/Helper")
        XCTAssertEqual(holders.last?.access.value, .readWrite)
    }

    /// Helpers sharing a name are told apart by their number, never merged.
    func testProcessesSharingANameAreDistinguishedByIdentifier() throws {
        let shared = "/private/tmp/shared.db"
        let model = present((10...12).map {
            reading([descriptor(pid: pid_t($0), fd: 5, path: shared, inode: 700)],
                    pid: pid_t($0), name: "Electron Helper")
        })
        let record = try XCTUnwrap(model.groups.first?.objects.first)
        let holders = model.holders(of: record)
        XCTAssertEqual(holders.count, 3)
        XCTAssertEqual(holders.map(\.processIdentity.pid), [10, 11, 12])
        XCTAssertEqual(Set(holders.map(\.id)).count, 3, "Three rows, and no two share an identity.")
    }

    func testTheAccessModeOfADescriptorIsShownWithItsOwnConfidence() throws {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a",
                                                 flags: 0x2)], pid: 10, name: "Fixture")])
        let record = try XCTUnwrap(model.groups.first?.objects.first)
        let holder = try XCTUnwrap(model.holders(of: record).first)
        XCTAssertEqual(holder.access.value, .write)
        XCTAssertEqual(holder.access.confidence?.level, .likely,
                       "The descriptor is certain; what its flags mean is a reading of them.")
    }

    func testAnUndecodableAccessModeIsShownAsAnAbsenceRatherThanAGuess() throws {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a",
                                                 flags: 0x8)], pid: 10, name: "Fixture")])
        let record = try XCTUnwrap(model.groups.first?.objects.first)
        let holder = try XCTUnwrap(model.holders(of: record).first)
        XCTAssertNil(holder.access.value)
        XCTAssertEqual(holder.access.absence?.reason, .unavailable)
    }

    // MARK: Search

    func testSearchMatchesPathsProcessNamesAndComponents() {
        let readings = [
            reading([descriptor(pid: 10, fd: 3, path: inHome("Documents/quarterly.pdf"), inode: 1)],
                    pid: 10, name: "Fixture", component: "Contents/MacOS/Fixture"),
            reading([descriptor(pid: 11, fd: 3, path: "/private/tmp/cache.bin", inode: 2)],
                    pid: 11, name: "Renderer Helper", component: "Contents/MacOS/Renderer"),
        ]
        func matches(_ query: String) -> [String] {
            OpenFilesPresentation(snapshot: snapshot(readings), hasSampled: true,
                                  searchText: query)
                .groups.flatMap { $0.objects.map(\.name) }
        }
        XCTAssertEqual(matches("quarterly"), ["quarterly.pdf"], "By file name.")
        XCTAssertEqual(matches("Documents"), ["quarterly.pdf"], "By part of the path.")
        XCTAssertEqual(matches("Renderer Helper"), ["cache.bin"], "By process name.")
        XCTAssertEqual(matches("Contents/MacOS/Renderer"), ["cache.bin"], "By component.")
        XCTAssertEqual(matches("QUARTERLY"), ["quarterly.pdf"], "Case does not matter.")
        XCTAssertEqual(matches("nothing-like-this"), [])
    }

    func testIndexedSearchMatchesReferenceForSharedObjectsAndProcessIdentities() {
        let readings = [
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/Alpha", inode: 1),
                     descriptor(pid: 10, fd: 4, path: "/private/tmp/Beta", inode: 2)],
                    pid: 10, name: "First Helper", component: "Contents/MacOS/Worker"),
            reading([descriptor(pid: 11, fd: 5, path: "/private/tmp/Gamma", inode: 1),
                     descriptor(pid: 11, fd: 6, path: "/private/tmp/Delta", inode: 3)],
                    pid: 11, name: "Second Helper"),
            // Preserve the established first-reading semantics even for repeated identities.
            reading([], pid: 10, name: "Z Last", component: "Hidden Name"),
        ]
        let observation = snapshot(readings)
        for query in ["alpha", "GAMMA", "helper", "first", "second", "worker",
                      "beta", "delta", "Hidden Name", "missing"] {
            let expected = observation.objects.filter {
                OpenFilesPresentation.matches($0, query: query, snapshot: observation)
            }.map(\.id)
            let result = OpenFilesPresentation(snapshot: observation, hasSampled: true,
                                               searchText: query)
            XCTAssertEqual(result.groups.flatMap { $0.objects.map(\.id) }, expected, query)
            XCTAssertEqual(result.matchedObjectCount, expected.count, query)
        }
    }

    func testAnObjectMatchesOnAnyOfItsObservedPaths() {
        let readings = [
            reading([descriptor(pid: 10, fd: 3, path: inHome("Documents/notes.db"), inode: 900)],
                    pid: 10, name: "Fixture"),
            reading([descriptor(pid: 11, fd: 4,
                                path: inHome("Library/Application Support/Fixture/notes.db"),
                                inode: 900)], pid: 11, name: "Fixture Helper"),
        ]
        let model = OpenFilesPresentation(snapshot: snapshot(readings), hasSampled: true,
                                          searchText: "Application Support")
        XCTAssertEqual(model.matchedObjectCount, 1,
                       "The second name is as searchable as the first.")
    }

    func testASearchThatHidesEverythingSaysSoRatherThanLookingEmpty() {
        let model = present([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                     pid: 10, name: "Fixture")], search: "zzzz")
        XCTAssertEqual(model.state, .observed, "There are observations; the search hid them.")
        XCTAssertTrue(model.isFilteredToNothing)
        XCTAssertTrue(model.groups.isEmpty)
        XCTAssertEqual(model.objectCount, 1, "The totals still describe the snapshot.")
    }

    // MARK: Stability across refreshes

    func testTheArrangementIsTheSameForTheSameObservations() {
        let readings = [
            reading([descriptor(pid: 11, fd: 3, path: "/private/tmp/z", inode: 2)],
                    pid: 11, name: "B"),
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1)],
                    pid: 10, name: "A"),
        ]
        let first = OpenFilesPresentation(snapshot: snapshot(readings), hasSampled: true)
        let second = OpenFilesPresentation(snapshot: snapshot(readings.reversed()), hasSampled: true)
        XCTAssertEqual(first.groups.flatMap { $0.objects.map(\.id) },
                       second.groups.flatMap { $0.objects.map(\.id) })
    }

    /// Row identity is the filesystem object, so a refresh does not renumber the list.
    func testRowIdentityIsTheObjectRatherThanItsPositionOrDescriptor() {
        let model = present([reading([
            descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1),
            descriptor(pid: 10, fd: 4, path: "/private/tmp/b", inode: 2),
        ], pid: 10, name: "Fixture")])
        let ids = model.groups.flatMap { $0.objects.map(\.id) }
        XCTAssertEqual(ids, [FileObjectIdentity(deviceID: 1, inode: 1),
                             FileObjectIdentity(deviceID: 1, inode: 2)])

        // The same file on a later sample, reached through a different descriptor number.
        let later = present([reading([
            descriptor(pid: 10, fd: 21, path: "/private/tmp/a", inode: 1),
            descriptor(pid: 10, fd: 22, path: "/private/tmp/b", inode: 2),
        ], pid: 10, name: "Fixture")])
        XCTAssertEqual(later.groups.flatMap { $0.objects.map(\.id) }, ids,
                       "A reused descriptor number must not become a new row.")
    }

    // MARK: Performance

    func testAPaneSizedLikeABrowserIsArrangedQuickly() {
        var descriptors: [OpenFileDescriptor] = []
        for index in 0..<1_000 {
            let pid = pid_t(10 + index % 24)
            let inode = UInt64(index % 500)
            descriptors.append(descriptor(pid: pid, fd: Int32(3 + index),
                                          path: "/private/var/folders/x/file-\(index)",
                                          inode: inode))
        }
        var readings: [ProcessFileReading] = []
        for pid in 10..<34 {
            readings.append(reading(descriptors.filter { $0.process.pid == pid_t(pid) },
                                    pid: pid_t(pid), name: "Helper \(pid)"))
        }
        let snapshot = snapshot(readings)
        XCTAssertEqual(snapshot.descriptorCount, 1_000)
        XCTAssertEqual(snapshot.objectCount, 500)

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<20 {
                _ = OpenFilesPresentation(snapshot: snapshot, hasSampled: true, searchText: "file-1")
            }
        }
        XCTAssertLessThan(elapsed, .milliseconds(500),
                          "Twenty arrangements of a browser-sized snapshot, searched each time.")
    }
}
