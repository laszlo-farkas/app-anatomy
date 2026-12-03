import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The open-files document, which is a contract rather than a rendering.
///
/// A pane's wording can be rewritten; a JSON key something parses cannot. These hold the shape,
/// and — more importantly — the three things the document must never say: that a location is an
/// owner, that an access mode is activity, or that a process which could not be read had nothing
/// open.
final class OpenFileExportTests: XCTestCase {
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
                         component: String? = nil, ownership: RelationshipConfidence = .confirmed,
                         sockets: Int = 0, volatile: Int = 0,
                         unnamed: Int = 0) -> ProcessFileReading {
        ProcessFileReading(
            process: identity(pid), processName: name, component: component, ownership: ownership,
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
                         startedAt: Date(timeIntervalSince1970: 2_000),
                         completedAt: Date(timeIntervalSince1970: 2_001))
    }

    private func document(_ readings: [ProcessFileReading]) -> OpenFileExport.Document {
        OpenFileExport.document(snapshot(readings), application: application,
                                bundleIdentifier: "com.example.Fixture")
    }

    /// The document as a script would read it, through a real JSON parser.
    private func parsed(_ readings: [ProcessFileReading]) throws -> [String: Any] {
        let text = try OpenFileExport.json(snapshot(readings), application: application,
                                           bundleIdentifier: "com.example.Fixture")
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    private func inHome(_ tail: String) -> String { "\(Self.home)/\(tail)" }

    // MARK: Shape

    func testTheDocumentCarriesTheSchemaAndTheExpectedSections() throws {
        let json = try parsed([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                       pid: 10, name: "Fixture")])
        XCTAssertEqual(json["schema"] as? String, "appanatomy.open-files/1")
        for section in ["application", "sample", "coverage", "summary", "processes",
                        "filesystemObjects", "features", "generatedAt"] {
            XCTAssertNotNil(json[section], "The document is missing \(section).")
        }
    }

    func testTheDocumentIsValidJSONAndDecodesBack() throws {
        let text = try OpenFileExport.json(
            snapshot([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                              pid: 10, name: "Fixture")]),
            application: application)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(OpenFileExport.Document.self, from: Data(text.utf8))
        XCTAssertEqual(decoded.schema, "appanatomy.open-files/1")
        XCTAssertEqual(decoded.filesystemObjects.count, 1)
        XCTAssertEqual(decoded.processes.count, 1)
    }

    func testTheSampleIsAWindowRatherThanAnInstant() throws {
        let document = document([reading([], pid: 10, name: "Fixture")])
        XCTAssertEqual(document.sample.durationSeconds, 1, accuracy: 0.001)
        XCTAssertTrue(document.sample.note.contains("one after another"))
        XCTAssertTrue(document.sample.note.contains("single instant"),
                      "The note has to deny simultaneity explicitly.")
    }

    func testTheApplicationBlockOnlyCarriesWhatIsKnown() {
        let document = OpenFileExport.document(snapshot([]), application: application)
        XCTAssertEqual(document.application.name, "Fixture")
        XCTAssertEqual(document.application.path, "/Applications/Fixture.app")
        XCTAssertNil(document.application.bundleIdentifier,
                     "Nothing is invented for an identifier that was not supplied.")
    }

    // MARK: Coverage and counts

    func testCoverageIsStructuredRatherThanASentenceAlone() throws {
        let json = try parsed([
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")], pid: 10, name: "Main"),
            absent(.accessRestricted(because: "Refused."), pid: 11, name: "Helper"),
            absent(.unavailable(because: "Exited."), pid: 12, name: "Updater"),
            absent(.unreadable(because: "Failed."), pid: 13, name: "Broken"),
        ])
        let coverage = try XCTUnwrap(json["coverage"] as? [String: Any])
        XCTAssertEqual(coverage["extent"] as? String, "partial")
        XCTAssertEqual(coverage["discoveredProcessCount"] as? Int, 4)
        XCTAssertEqual(coverage["inspectedProcessCount"] as? Int, 1)
        XCTAssertEqual(coverage["restrictedProcessCount"] as? Int, 1)
        XCTAssertEqual(coverage["exitedProcessCount"] as? Int, 1)
        XCTAssertEqual(coverage["undeterminedProcessCount"] as? Int, 1)
        XCTAssertNotNil(coverage["summary"] as? String)
    }

    func testCompleteAndZeroCoverageAreWrittenAsThemselves() throws {
        let complete = try parsed([reading([], pid: 10, name: "Main")])
        XCTAssertEqual((complete["coverage"] as? [String: Any])?["extent"] as? String, "complete")

        let none = try parsed([absent(.accessRestricted(because: "Refused."), pid: 10, name: "Main")])
        XCTAssertEqual((none["coverage"] as? [String: Any])?["extent"] as? String, "none")
    }

    func testANotRunningApplicationIsZeroProcessesRatherThanZeroFiles() throws {
        let json = try parsed([])
        let coverage = try XCTUnwrap(json["coverage"] as? [String: Any])
        XCTAssertEqual(coverage["discoveredProcessCount"] as? Int, 0)
        XCTAssertEqual((json["processes"] as? [Any])?.count, 0,
                       "No process rows are manufactured for an application that is not running.")
        XCTAssertTrue(try XCTUnwrap(coverage["summary"] as? String).contains("No running process"))
    }

    func testTheSummaryCountsAreAllPresent() throws {
        let json = try parsed([
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1),
                     descriptor(pid: 10, fd: 4, path: "/private/tmp/b", inode: 2, links: 0)],
                    pid: 10, name: "Main", sockets: 7, volatile: 2, unnamed: 3),
        ])
        let summary = try XCTUnwrap(json["summary"] as? [String: Any])
        XCTAssertEqual(summary["filesystemObjectCount"] as? Int, 2)
        XCTAssertEqual(summary["descriptorCount"] as? Int, 2)
        XCTAssertEqual(summary["socketDescriptorCount"] as? Int, 7)
        XCTAssertEqual(summary["volatileDescriptorCount"] as? Int, 2)
        XCTAssertEqual(summary["unnamedDescriptorCount"] as? Int, 3)
        XCTAssertEqual(summary["deletedButOpenObjectCount"] as? Int, 1)
    }

    func testEveryProcessRowSaysHowFirmlyItWasEstablishedToBelongHere() throws {
        let json = try parsed([
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1)],
                    pid: 10, name: "Main", component: "Contents/MacOS/Main"),
            reading([descriptor(pid: 11, fd: 3, path: "/private/tmp/b", inode: 2)],
                    pid: 11, name: "Neighbour", ownership: .possible)
        ])
        let processes = try XCTUnwrap(json["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.map { $0["ownership"] as? String }, ["Confirmed", "Possible"],
                       "A document whose summary counts both must let a reader tell them apart.")
    }

    func testTheSummaryCountsWeakerProcessesAndTheRowsAreWhatSaysSo() throws {
        let json = try parsed([
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1)],
                    pid: 10, name: "Main"),
            reading([descriptor(pid: 11, fd: 3, path: "/private/tmp/b", inode: 2)],
                    pid: 11, name: "Neighbour", ownership: .possible)
        ])
        let summary = try XCTUnwrap(json["summary"] as? [String: Any])
        XCTAssertEqual(summary["filesystemObjectCount"] as? Int, 2,
                       "The summary is over every process asked, which is what it has always been.")
        let processes = try XCTUnwrap(json["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.count, 2, "And every contributor to it is listed.")
    }

    func testTheOwnershipGradeSaysNothingAboutWhetherTheProcessAnswered() throws {
        let json = try parsed([
            reading([descriptor(pid: 11, fd: 3, path: "/private/tmp/b", inode: 2)],
                    pid: 11, name: "Neighbour", ownership: .possible)
        ])
        let row = try XCTUnwrap((json["processes"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["ownership"] as? String, "Possible")
        let inspection = try XCTUnwrap(row["inspection"] as? [String: Any])
        XCTAssertEqual(inspection["status"] as? String, "known")
        XCTAssertEqual(inspection["value"] as? Int, 1)
        XCTAssertEqual(inspection["confidence"] as? String, "Confirmed",
                       "Weaker evidence for membership does not weaken the reading taken from it.")
    }

    // MARK: Processes

    /// The single most important thing the document must not do.
    func testARefusedProcessCarriesItsReasonRatherThanAnEmptyFileList() throws {
        let json = try parsed([
            absent(.accessRestricted(because: "macOS refuses the descriptor list."),
                   pid: 11, name: "Privileged Helper"),
        ])
        let process = try XCTUnwrap((json["processes"] as? [[String: Any]])?.first)
        let inspection = try XCTUnwrap(process["inspection"] as? [String: Any])
        XCTAssertEqual(inspection["status"] as? String, "Access Restricted")
        XCTAssertNotNil(inspection["reason"] as? String)
        XCTAssertNil(inspection["value"], "A refusal has no count, not a count of zero.")
        XCTAssertNil(process["files"], "There is no file list to be empty.")
    }

    func testAnExitedProcessAndAnUnreadableOneKeepTheirOwnReasons() throws {
        let json = try parsed([
            absent(.unavailable(because: "It exited."), pid: 11, name: "Updater"),
            absent(.unreadable(because: "The read failed."), pid: 12, name: "Broken"),
        ])
        let processes = try XCTUnwrap(json["processes"] as? [[String: Any]])
        let statuses = processes.compactMap { ($0["inspection"] as? [String: Any])?["status"] as? String }
        XCTAssertEqual(Set(statuses), ["Unavailable", "Unable to Read"])
    }

    func testAProcessWithNothingOpenIsKnownZeroRatherThanAbsent() throws {
        let json = try parsed([reading([], pid: 10, name: "Main")])
        let process = try XCTUnwrap((json["processes"] as? [[String: Any]])?.first)
        let inspection = try XCTUnwrap(process["inspection"] as? [String: Any])
        XCTAssertEqual(inspection["status"] as? String, "known")
        XCTAssertEqual(inspection["value"] as? Int, 0, "Asked, and the answer is none.")
        XCTAssertNotNil(inspection["confidence"])
    }

    func testProcessesSharingANameAreDistinguishedByIdentity() throws {
        let json = try parsed((10...12).map {
            reading([], pid: pid_t($0), name: "Electron Helper")
        })
        let processes = try XCTUnwrap(json["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.count, 3)
        XCTAssertEqual(processes.compactMap { $0["pid"] as? Int }, [10, 11, 12])
        XCTAssertTrue(processes.allSatisfy { $0["startedAt"] != nil },
                      "The start time is part of the identity, not decoration.")
    }

    func testEveryDiscoveredProcessAppearsWhetherOrNotItAnswered() throws {
        let json = try parsed([
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")], pid: 10, name: "Main"),
            absent(.accessRestricted(because: "Refused."), pid: 11, name: "Helper"),
        ])
        XCTAssertEqual((json["processes"] as? [Any])?.count, 2)
    }

    // MARK: Filesystem objects

    func testAnObjectIsIdentifiedByDeviceAndInodeRatherThanByPath() throws {
        let json = try parsed([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/x",
                                                   device: 7, inode: 55)], pid: 10, name: "Main")])
        let object = try XCTUnwrap((json["filesystemObjects"] as? [[String: Any]])?.first)
        XCTAssertEqual(object["device"] as? Int, 7)
        XCTAssertEqual(object["inode"] as? Int, 55)
        XCTAssertNil(object["id"], "There is no path-shaped identifier to mistake for one.")
        XCTAssertEqual(object["displayPath"] as? String, "/private/tmp/x")
    }

    func testTwoObjectsAtOnePathStayTwoAndOneObjectAtTwoPathsStaysOne() throws {
        let replaced = try parsed([
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/f", device: 1, inode: 1),
                     descriptor(pid: 10, fd: 4, path: "/private/tmp/f", device: 1, inode: 2)],
                    pid: 10, name: "Main"),
        ])
        XCTAssertEqual((replaced["filesystemObjects"] as? [Any])?.count, 2)

        let linked = try parsed([
            reading([descriptor(pid: 10, fd: 3, path: inHome("Documents/n.db"), inode: 9),
                     descriptor(pid: 10, fd: 4, path: inHome("Library/Application Support/F/n.db"),
                                inode: 9)], pid: 10, name: "Main"),
        ])
        let objects = try XCTUnwrap(linked["filesystemObjects"] as? [[String: Any]])
        XCTAssertEqual(objects.count, 1, "One object is written once, not once per location.")
        XCTAssertEqual((objects[0]["observedPaths"] as? [Any])?.count, 2)
    }

    func testOneInodeOnTwoDevicesStaysTwoObjects() throws {
        let json = try parsed([reading([
            descriptor(pid: 10, fd: 3, path: "/Volumes/A/x", device: 1, inode: 42),
            descriptor(pid: 10, fd: 4, path: "/Volumes/B/x", device: 2, inode: 42),
        ], pid: 10, name: "Main")])
        XCTAssertEqual((json["filesystemObjects"] as? [Any])?.count, 2)
    }

    func testDeletedButOpenIsWrittenWithTheLinkCountItCameFrom() throws {
        let json = try parsed([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/gone",
                                                   links: 0)], pid: 10, name: "Main")])
        let object = try XCTUnwrap((json["filesystemObjects"] as? [[String: Any]])?.first)
        XCTAssertEqual(object["deletedButOpen"] as? Bool, true)
        XCTAssertEqual(object["linkCount"] as? Int, 0)
    }

    func testKindsAreWrittenAsStableKeysBesideTheirLabels() throws {
        let json = try parsed([reading([
            descriptor(pid: 10, fd: 3, path: "/private/tmp/f", inode: 1),
            descriptor(pid: 10, fd: 4, path: "/private/tmp/d", inode: 2, kind: .directory),
            descriptor(pid: 10, fd: 5, path: "/private/tmp/s", inode: 3, kind: .socket),
        ], pid: 10, name: "Main")])
        let objects = try XCTUnwrap(json["filesystemObjects"] as? [[String: Any]])
        let kinds = Dictionary(uniqueKeysWithValues: objects.map {
            ($0["kind"] as? String ?? "", $0["kindLabel"] as? String ?? "")
        })
        XCTAssertEqual(kinds["regularFile"], "Regular file")
        XCTAssertEqual(kinds["directory"], "Folder")
        XCTAssertEqual(kinds["socket"], "Unix socket",
                       "A named socket on the filesystem is a file, not a connection.")
    }

    func testOnlyARegularFileCarriesASize() throws {
        let json = try parsed([reading([
            descriptor(pid: 10, fd: 3, path: "/private/tmp/f", inode: 1),
            descriptor(pid: 10, fd: 4, path: "/private/tmp/d", inode: 2, kind: .directory),
        ], pid: 10, name: "Main")])
        let objects = try XCTUnwrap(json["filesystemObjects"] as? [[String: Any]])
        let byKind = Dictionary(uniqueKeysWithValues: objects.map { ($0["kind"] as? String ?? "", $0) })
        XCTAssertEqual(try XCTUnwrap(byKind["regularFile"])["sizeBytes"] as? Int, 2_048)
        XCTAssertNil(try XCTUnwrap(byKind["directory"])["sizeBytes"],
                     "A directory's vnode size is not a file size and is not written as one.")
    }

    // MARK: Observed paths — location, never ownership

    func testEachObservedPathCarriesItsLocationAsAKeyAndALabel() throws {
        let json = try parsed([reading([descriptor(pid: 10, fd: 3,
                                                   path: inHome("Documents/contract.pdf"))],
                                       pid: 10, name: "Main")])
        let object = try XCTUnwrap((json["filesystemObjects"] as? [[String: Any]])?.first)
        let path = try XCTUnwrap((object["observedPaths"] as? [[String: Any]])?.first)
        XCTAssertEqual(path["relationship"] as? String, "userFile")
        XCTAssertEqual(path["relationshipLabel"] as? String, "User File")
        XCTAssertEqual(path["confidence"] as? String, "Confirmed")
        let explanation = try XCTUnwrap(path["explanation"] as? String)
        XCTAssertTrue(explanation.contains("not that it belongs to the application"))
    }

    /// The document must not contain a field or a key that reads as ownership.
    func testNoFieldInTheDocumentNamesAnOwner() throws {
        let text = try OpenFileExport.json(snapshot([reading([
            descriptor(pid: 10, fd: 3, path: inHome("Documents/a.pdf"), inode: 1),
            descriptor(pid: 10, fd: 4, path: inHome("Library/Application Support/F/b"), inode: 2),
            descriptor(pid: 10, fd: 5, path: inHome("Library/Group Containers/g/c"), inode: 3),
        ], pid: 10, name: "Main")]), application: application)
        let json = try JSONSerialization.jsonObject(with: Data(text.utf8))

        var keys: Set<String> = []
        func walk(_ value: Any) {
            if let object = value as? [String: Any] {
                keys.formUnion(object.keys)
                object.values.forEach(walk)
            } else if let array = value as? [Any] {
                array.forEach(walk)
            }
        }
        walk(json)
        for forbidden in ["owner", "owns", "ownedBy", "belongsTo", "applicationData",
                          "isApplicationData", "readActivity", "writeActivity",
                          "didRead", "didWrite"] {
            XCTAssertFalse(keys.contains(forbidden), "The schema contains “\(forbidden)”.")
        }
        XCTAssertTrue(keys.contains("relationship"))
        XCTAssertTrue(keys.contains("accessMode"))
    }

    // MARK: Holders and access mode

    func testEveryDescriptorAppearsAsItsOwnHolder() throws {
        let shared = "/private/tmp/database.sqlite"
        let json = try parsed([
            reading([descriptor(pid: 10, fd: 12, path: shared, inode: 5),
                     descriptor(pid: 10, fd: 18, path: shared, inode: 5)],
                    pid: 10, name: "Main", component: "Contents/MacOS/Fixture"),
            reading([descriptor(pid: 11, fd: 9, path: shared, inode: 5, flags: 0x3)],
                    pid: 11, name: "Helper"),
        ])
        let object = try XCTUnwrap((json["filesystemObjects"] as? [[String: Any]])?.first)
        let holders = try XCTUnwrap(object["holders"] as? [[String: Any]])
        XCTAssertEqual(holders.count, 3)
        XCTAssertEqual(holders.compactMap { $0["descriptor"] as? Int }, [12, 18, 9])
        XCTAssertEqual(holders[0]["component"] as? String, "Contents/MacOS/Fixture")
        XCTAssertTrue(holders.allSatisfy { $0["observedAt"] != nil })
    }

    func testAccessModesAreWrittenAsDeterminationsWithTheirConfidence() throws {
        let json = try parsed([reading([
            descriptor(pid: 10, fd: 3, path: "/private/tmp/r", inode: 1, flags: 0x1),
            descriptor(pid: 10, fd: 4, path: "/private/tmp/w", inode: 2, flags: 0x2),
            descriptor(pid: 10, fd: 5, path: "/private/tmp/rw", inode: 3, flags: 0x3),
        ], pid: 10, name: "Main")])
        let objects = try XCTUnwrap(json["filesystemObjects"] as? [[String: Any]])
        var modes: [String: String] = [:]
        for object in objects {
            let holder = try XCTUnwrap((object["holders"] as? [[String: Any]])?.first)
            let access = try XCTUnwrap(holder["accessMode"] as? [String: Any])
            XCTAssertEqual(access["status"] as? String, "known")
            XCTAssertEqual(access["confidence"] as? String, "Likely",
                           "The flag encoding is undocumented; the document says so.")
            modes[try XCTUnwrap(object["displayPath"] as? String)] =
                try XCTUnwrap(access["value"] as? String)
        }
        XCTAssertEqual(modes["/private/tmp/r"], "Read")
        XCTAssertEqual(modes["/private/tmp/w"], "Write")
        XCTAssertEqual(modes["/private/tmp/rw"], "Read/Write")
    }

    func testAnUndecodableAccessModeIsAnAbsenceRatherThanAGuess() throws {
        let json = try parsed([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a",
                                                   flags: 0x8)], pid: 10, name: "Main")])
        let object = try XCTUnwrap((json["filesystemObjects"] as? [[String: Any]])?.first)
        let holder = try XCTUnwrap((object["holders"] as? [[String: Any]])?.first)
        let access = try XCTUnwrap(holder["accessMode"] as? [String: Any])
        XCTAssertEqual(access["status"] as? String, "Unavailable")
        XCTAssertNil(access["value"])
    }

    func testEvidenceIsWrittenInTheSharedShape() throws {
        let json = try parsed([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                       pid: 10, name: "Main")])
        let object = try XCTUnwrap((json["filesystemObjects"] as? [[String: Any]])?.first)
        let holder = try XCTUnwrap((object["holders"] as? [[String: Any]])?.first)
        let access = try XCTUnwrap(holder["accessMode"] as? [String: Any])
        let evidence = try XCTUnwrap((access["evidence"] as? [[String: Any]])?.first)
        for key in ["kind", "source", "strength", "polarity", "detail"] {
            XCTAssertNotNil(evidence[key], "Evidence is missing \(key).")
        }
        XCTAssertEqual(evidence["origin"] as? String, "Kernel")
    }

    // MARK: Features

    func testTheFeatureBlockNamesWhatIsAndIsNotInspected() throws {
        let json = try parsed([reading([], pid: 10, name: "Main", sockets: 12)])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        let byKey = Dictionary(uniqueKeysWithValues: features.map {
            ($0["key"] as? String ?? "", $0)
        })
        XCTAssertEqual(byKey["descriptorBackedFiles"]?["state"] as? String, "supported")
        XCTAssertEqual(byKey["resolvedPath"]?["state"] as? String, "supported")
        XCTAssertEqual(byKey["deletedButOpen"]?["state"] as? String, "supported")
        XCTAssertEqual(byKey["accessMode"]?["state"] as? String, "supportedWithCaveat")
    }

    /// macOS offers a supported way to read mapped regions; App Anatomy does not use it yet.
    /// Calling that a platform limit would blame the wrong party.
    func testMemoryMappedFilesAreNotImplementedRatherThanUnavailable() throws {
        let json = try parsed([reading([], pid: 10, name: "Main")])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        let mapped = try XCTUnwrap(features.first { $0["key"] as? String == "memoryMappedFiles" })
        XCTAssertEqual(mapped["state"] as? String, "notImplemented")
        XCTAssertNotEqual(mapped["state"] as? String, "unavailable")
        XCTAssertEqual(mapped["stateLabel"] as? String, "Not Implemented")
        let explanation = try XCTUnwrap(mapped["explanation"] as? String)
        XCTAssertTrue(explanation.contains("does not include them in this inspector yet"))
    }

    /// Nobody can recover the string a process passed to open(). That is a platform limit.
    func testTheOriginalSymlinkPathIsUnavailableRatherThanNotImplemented() throws {
        let json = try parsed([reading([], pid: 10, name: "Main")])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        let original = try XCTUnwrap(features.first { $0["key"] as? String == "originalSymlinkPath" })
        XCTAssertEqual(original["state"] as? String, "unavailable")
        XCTAssertNotEqual(original["state"] as? String, "notImplemented")
        XCTAssertNil(original["observedCount"], "There is no count of something unobservable.")
    }

    /// A decision not to watch is not a platform limit either.
    func testHistoryAndActivityAreNotMonitoredRatherThanUnavailable() throws {
        let json = try parsed([reading([], pid: 10, name: "Main")])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        for key in ["historicalActivity", "readWriteActivity"] {
            let feature = try XCTUnwrap(features.first { $0["key"] as? String == key })
            XCTAssertEqual(feature["state"] as? String, "notMonitored", "\(key)")
            XCTAssertNotEqual(feature["state"] as? String, "unavailable", "\(key)")
        }
    }

    func testSocketsPointAtTheNetworkInspectorWithTheCountObserved() throws {
        let json = try parsed([reading([], pid: 10, name: "Main", sockets: 146)])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        let sockets = try XCTUnwrap(features.first { $0["key"] as? String == "networkSockets" })
        XCTAssertEqual(sockets["state"] as? String, "availableElsewhere")
        XCTAssertEqual(sockets["destination"] as? String, "network")
        XCTAssertEqual(sockets["observedCount"] as? Int, 146,
                       "A cross-link with a number is a statement; without one it is a gesture.")
    }

    func testAFeatureWithNoDestinationWritesNoDestinationKey() throws {
        let json = try parsed([reading([], pid: 10, name: "Main")])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        let mapped = try XCTUnwrap(features.first { $0["key"] as? String == "memoryMappedFiles" })
        XCTAssertNil(mapped["destination"],
                     "An absent field rather than a null standing for a state.")
    }

    // MARK: Determinism

    func testTheDocumentIsByteIdenticalForTheSameObservations() throws {
        let readings = [
            reading([descriptor(pid: 11, fd: 3, path: "/private/tmp/z", inode: 2)],
                    pid: 11, name: "Zebra"),
            reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1)],
                    pid: 10, name: "Alpha"),
        ]
        let moment = Date(timeIntervalSince1970: 5_000)
        let forwards = try OpenFileExport.json(snapshot(readings), application: application,
                                               now: moment)
        let backwards = try OpenFileExport.json(snapshot(readings.reversed()),
                                                application: application, now: moment)
        XCTAssertEqual(forwards, backwards,
                       "A document that depended on syscall order could not be diffed.")
    }

    func testOrderingIsStableAcrossProcessesObjectsHoldersAndPaths() throws {
        let json = try parsed([
            reading([descriptor(pid: 12, fd: 9, path: "/private/tmp/b", inode: 2)],
                    pid: 12, name: "Zebra"),
            reading([descriptor(pid: 10, fd: 7, path: "/private/tmp/a", inode: 1),
                     descriptor(pid: 10, fd: 3, path: "/private/tmp/a", inode: 1)],
                    pid: 10, name: "Alpha"),
        ])
        let processes = try XCTUnwrap(json["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.compactMap { $0["name"] as? String }, ["Alpha", "Zebra"])
        let objects = try XCTUnwrap(json["filesystemObjects"] as? [[String: Any]])
        XCTAssertEqual(objects.compactMap { $0["displayPath"] as? String },
                       ["/private/tmp/a", "/private/tmp/b"])
        let holders = try XCTUnwrap(objects[0]["holders"] as? [[String: Any]])
        XCTAssertEqual(holders.compactMap { $0["descriptor"] as? Int }, [3, 7])
    }

    // MARK: Markdown

    func testTheMarkdownReportSaysWhatTheDocumentSays() {
        let text = OpenFileExport.markdown(snapshot([
            reading([descriptor(pid: 10, fd: 3, path: inHome("Documents/a.pdf"), inode: 1)],
                    pid: 10, name: "Main"),
            absent(.accessRestricted(because: "Refused."), pid: 11, name: "Helper"),
        ]), application: application)
        XCTAssertTrue(text.contains("# Open Files — Fixture"))
        XCTAssertTrue(text.contains("## User File (1)"))
        XCTAssertTrue(text.contains("## Not Inspected"))
        XCTAssertTrue(text.contains("Helper"))
        XCTAssertTrue(text.contains("## What Is Inspected"))
        XCTAssertTrue(text.contains("not the state of the system at a single instant"))
        XCTAssertFalse(text.lowercased().contains("wrote"))
    }

    // MARK: The legacy projection is gone

    /// Nothing in the export path can reach the removed compatibility shape, because there is
    /// no longer one to reach.
    func testTheSnapshotOffersNoPathAggregatedProjection() {
        let snapshot = snapshot([reading([descriptor(pid: 10, fd: 3, path: "/private/tmp/a")],
                                         pid: 10, name: "Main")])
        // `files`, `issues`, `insideBundle`, `outsideBundle` and `capturedAt` are gone; the
        // readings and the objects they describe are what remains.
        XCTAssertEqual(snapshot.objects.count, 1)
        XCTAssertEqual(snapshot.readings.count, 1)
        XCTAssertEqual(snapshot.completedAt, Date(timeIntervalSince1970: 2_001))
    }
}
