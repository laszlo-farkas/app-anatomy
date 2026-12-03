import Darwin
import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// What the inspector says it does and does not observe.
///
/// The distinction under test throughout is between a capability and a determination: what this
/// inspector is able to answer is a fact about the inspector, and is true whether or not any
/// particular file has an answer today.
final class OpenFileCapabilityTests: XCTestCase {
    private func snapshot(sockets: Int = 0, objects: Int = 0,
                          processes: Int = 1) -> OpenFileSnapshot {
        let descriptors = (0..<objects).map { index in
            OpenFileDescriptor(
                process: ProcessIdentity(pid: 10, startedAt: Date(timeIntervalSince1970: 1)),
                descriptor: Int32(3 + index), path: "/private/tmp/f\(index)", isPathComplete: true,
                kind: .regularFile,
                object: FileObjectIdentity(deviceID: 1, inode: UInt64(index)), linkCount: 1,
                sizeBytes: 10, access: OpenFileInspector.accessMode(0x1), observedAt: Date())
        }
        let readings: [ProcessFileReading] = (0..<processes).map { index in
            let identity = ProcessIdentity(pid: pid_t(10 + index), startedAt: Date(timeIntervalSince1970: 1))
            let files: [OpenFileDescriptor] = index == 0 ? descriptors : []
            let reading: Determination<[OpenFileDescriptor]> = .known(files, .observed("Read for the test.", by: .openFiles))
            let socketCount = index == 0 ? sockets : 0
            return ProcessFileReading(process: identity, processName: "Process \(index)", component: nil,
                                      descriptors: reading, socketDescriptorCount: socketCount, observedAt: Date())
        }
        return OpenFileSnapshot(applicationURL: URL(fileURLWithPath: "/Applications/Fixture.app"),
                                readings: readings, startedAt: Date(), completedAt: Date())
    }

    private func report(sockets: Int = 0, objects: Int = 0) -> OpenFileCapability {
        OpenFileCapability.report(for: snapshot(sockets: sockets, objects: objects))
    }

    // MARK: The vocabulary

    /// Nothing may be asserted without a reason, which is what keeps this from becoming a
    /// feature list.
    func testEveryFeatureHasAKeyANameAStateAndAnExplanation() {
        for feature in report().features {
            XCTAssertFalse(feature.key.isEmpty)
            XCTAssertFalse(feature.name.isEmpty)
            XCTAssertFalse(feature.explanation.isEmpty, "\(feature.key) explains nothing.")
            XCTAssertFalse(feature.state.label.isEmpty)
            XCTAssertFalse(feature.state.key.isEmpty)
        }
    }

    func testFeatureKeysAreUniqueAndStableRatherThanDerivedFromLabels() {
        let features = report().features
        XCTAssertEqual(Set(features.map(\.key)).count, features.count)
        for feature in features {
            XCTAssertNotEqual(feature.key, feature.name,
                              "A key taken from a label changes when the label is reworded.")
            XCTAssertFalse(feature.key.contains(" "))
        }
    }

    /// The state words are the ones `Absence` already uses, so one idea never reaches a reader
    /// under two names.
    func testStateLabelsMatchTheSharedAbsenceVocabulary() {
        XCTAssertEqual(OpenFileCapability.State.notImplemented.label, "Not Implemented")
        XCTAssertEqual(OpenFileCapability.State.unavailable.label, "Unavailable")
        XCTAssertEqual(OpenFileCapability.State.notMonitored.label, "Not Monitored")
        XCTAssertEqual(OpenFileCapability.State.availableElsewhere(.network).label,
                       "In Network Inspector")
        XCTAssertEqual(OpenFileCapability.State.notImplemented.label,
                       Absence.Reason.notImplemented.rawValue)
        XCTAssertEqual(OpenFileCapability.State.notMonitored.label,
                       Absence.Reason.notMonitored.rawValue)
    }

    // MARK: The states that matter

    func testWhatIsObserved() throws {
        let capability = report(objects: 3)
        XCTAssertEqual(capability["descriptorBackedFiles"]?.state, .supported)
        XCTAssertEqual(capability["perProcessInspection"]?.state, .supported)
        XCTAssertEqual(capability["resolvedPath"]?.state, .supported)
        XCTAssertEqual(capability["deletedButOpen"]?.state, .supported)
        XCTAssertEqual(capability["filesystemObjectIdentity"]?.state, .supported)
        XCTAssertEqual(capability["descriptorBackedFiles"]?.observedCount, 3)
    }

    /// The access mode works, and rests on an undocumented encoding. Both are true, and the
    /// capability says the second so the readings' `Likely` is not a mystery.
    func testAccessModeIsSupportedWithItsCaveatStated() throws {
        let feature = try XCTUnwrap(report()["accessMode"])
        XCTAssertEqual(feature.state, .supportedWithCaveat)
        XCTAssertTrue(feature.state.isObserved, "It is still an answer.")
        XCTAssertTrue(feature.explanation.contains("not published as an interface contract"))
        XCTAssertTrue(feature.explanation.contains("never that anything was read or written"))
    }

    /// macOS offers a supported way; App Anatomy does not use it yet. Blaming the platform
    /// would send a reader to look for a permission that does not exist.
    func testMemoryMappedFilesAreNotImplementedAndNotUnavailable() throws {
        let feature = try XCTUnwrap(report()["memoryMappedFiles"])
        XCTAssertEqual(feature.state, .notImplemented)
        XCTAssertNotEqual(feature.state, .unavailable)
        XCTAssertEqual(feature.state.label, "Not Implemented")
        XCTAssertTrue(feature.explanation.contains("macOS provides a supported way"))
        XCTAssertTrue(feature.explanation.contains("does not include them in this inspector yet"))
    }

    /// Nobody can recover the string a process passed to open(). That one really is the
    /// platform's limit.
    func testTheOriginalSymlinkPathIsUnavailableAndNotNotImplemented() throws {
        let feature = try XCTUnwrap(report()["originalSymlinkPath"])
        XCTAssertEqual(feature.state, .unavailable)
        XCTAssertNotEqual(feature.state, .notImplemented)
        XCTAssertTrue(feature.explanation.contains("recorded nowhere"))
    }

    func testHistoryAndActivityAreNotMonitoredAndNotUnavailable() throws {
        for key in ["historicalActivity", "readWriteActivity"] {
            let feature = try XCTUnwrap(report()[key])
            XCTAssertEqual(feature.state, .notMonitored, "\(key)")
            XCTAssertNotEqual(feature.state, .unavailable, "\(key)")
            XCTAssertNotEqual(feature.state, .notImplemented, "\(key)")
        }
        XCTAssertTrue(try XCTUnwrap(report()["readWriteActivity"]).explanation
            .contains("different thing from what it then did with it"))
    }

    func testTheThreeUnobservedReasonsAreThreeDifferentStates() {
        let capability = report()
        let states = ["memoryMappedFiles", "originalSymlinkPath", "historicalActivity"]
            .compactMap { capability[$0]?.state }
        XCTAssertEqual(Set(states).count, 3,
                       "Not implemented, unavailable and not monitored are not one idea.")
    }

    // MARK: The socket boundary

    func testSocketsPointAtTheNetworkInspectorAndCarryTheCount() throws {
        let feature = try XCTUnwrap(report(sockets: 146)["networkSockets"])
        XCTAssertEqual(feature.state, .availableElsewhere(.network))
        XCTAssertEqual(feature.destination, .network)
        XCTAssertEqual(feature.observedCount, 146)
    }

    /// A pointer to a pane with nothing in it is not worth showing, so it is kept out of the
    /// list a reader is offered — while staying in `features`, where a document records the
    /// boundary either way.
    func testAnEmptySocketCountIsRecordedButNotOffered() throws {
        let capability = report(sockets: 0)
        XCTAssertEqual(capability["networkSockets"]?.observedCount, 0)
        XCTAssertNotNil(capability["networkSockets"], "The boundary is still documented.")
        XCTAssertFalse(capability.unobserved.contains { $0.key == "networkSockets" },
                       "Nobody is sent to a pane that has nothing for them.")

        let withSockets = report(sockets: 3)
        XCTAssertTrue(withSockets.unobserved.contains { $0.key == "networkSockets" })
    }

    func testTheUnobservedListIsWhatIsNotBeingAnswered() {
        let keys = Set(report(sockets: 5).unobserved.map(\.key))
        XCTAssertEqual(keys, ["networkSockets", "memoryMappedFiles", "originalSymlinkPath",
                              "historicalActivity", "readWriteActivity"])
    }

    // MARK: Capability is not determination

    /// The whole reason this type exists separately.
    func testACapabilityIsAboutTheInspectorRatherThanAboutOneObservation() throws {
        // Access mode inspection is supported…
        XCTAssertTrue(try XCTUnwrap(report()["accessMode"]).state.isObserved)
        // …and this particular descriptor's access mode is unavailable. Both true at once.
        let determination = OpenFileInspector.accessMode(0x8)
        XCTAssertEqual(determination.absence?.reason, .unavailable)
    }

    /// Only the counts move with the snapshot. Every state is the same whichever application
    /// is being looked at, or an empty pane would read as an unsupported one.
    func testStatesDoNotChangeWithWhatWasFound() {
        let empty = OpenFileCapability.report(for: .empty)
        let full = report(sockets: 20, objects: 40)
        XCTAssertEqual(empty.features.map(\.key), full.features.map(\.key))
        XCTAssertEqual(empty.features.map(\.state.key), full.features.map(\.state.key))
        XCTAssertEqual(empty["descriptorBackedFiles"]?.observedCount, 0)
        XCTAssertEqual(full["descriptorBackedFiles"]?.observedCount, 40)
    }

    // MARK: Wording

    func testNoCapabilityExplanationClaimsOwnershipOrActivity() {
        for feature in report(sockets: 4, objects: 4).features {
            let words = feature.explanation.lowercased()
            for claim in ["belongs to this application", "owned by this application",
                          "the application wrote", "the application read"] {
                XCTAssertFalse(words.contains(claim), "\(feature.key): “\(feature.explanation)”")
            }
        }
    }
}
