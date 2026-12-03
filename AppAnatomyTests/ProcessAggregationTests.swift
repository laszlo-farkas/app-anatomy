import XCTest
@testable import AnatomyCore

/// What an application-level number is allowed to claim.
///
/// Every per-process reading in this app is already honest: ownership is graded from evidence,
/// and a measurement macOS refuses is `nil` rather than zero. These tests are about what happens
/// when those readings are added together, because that is where both honesties were being lost
/// — a sum over an undifferentiated list published `possible` membership as settled, and
/// `?? 0` published a refusal as a measurement of nothing.
final class ProcessAggregationTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    /// A process whose ownership grade is produced by evidence of the given strength, the same
    /// way the resolver produces it. Nothing here assigns a confidence directly, because
    /// nothing in the product may.
    private func process(_ pid: pid_t, strength: EvidenceStrength,
                         classification: ProcessClassification = .helper,
                         footprint: UInt64? = 100, resident: UInt64? = 50,
                         threads: Int? = 2, cpu: Duration? = .seconds(1)) -> RunningProcess {
        RunningProcess(
            identity: ProcessIdentity(pid: pid, startedAt: base),
            parentID: 1, name: "Process \(pid)",
            executableURL: URL(fileURLWithPath: "/Applications/Example.app/\(pid)"),
            classification: classification,
            ownership: ProcessOwnership(
                summary: "Component",
                evidence: [RelationshipEvidence(
                    .sameTeam, from: .runtime, detail: "Evidence of strength \(strength).",
                    value: "x", strength: strength)]),
            state: .running,
            metrics: ProcessMetrics(cpuTime: cpu, residentBytes: resident,
                                    physicalFootprintBytes: footprint, threadCount: threads))
    }

    private func snapshot(_ processes: [RunningProcess],
                          at offset: TimeInterval = 0) -> ProcessSnapshot {
        ProcessSnapshot(processes: processes, capturedAt: base.addingTimeInterval(offset))
    }

    // MARK: Ownership survives aggregation

    func testTheGradeTheEvidenceProducedIsTheGradeTheAggregateSeparatesOn() {
        let sample = snapshot([
            process(1, strength: .decisive),
            process(2, strength: .decisive),
            process(3, strength: .strong),
            process(4, strength: .moderate)
        ])
        XCTAssertEqual(sample.confirmedProcesses.map(\.pid), [1, 2])
        XCTAssertEqual(sample.qualifiedProcesses.map(\.pid), [3, 4])
        XCTAssertEqual(sample.processCount.confirmed.value, 2)
        XCTAssertEqual(sample.processCount.qualified.value, 2)
    }

    func testEveryDerivedTotalKeepsTheTwoPopulationsApart() {
        let sample = snapshot([
            process(1, strength: .decisive, footprint: 1_000, resident: 100, threads: 10),
            process(2, strength: .moderate, footprint: 7_000, resident: 700, threads: 70)
        ])
        XCTAssertEqual(sample.footprintBytes.confirmed.value, 1_000)
        XCTAssertEqual(sample.footprintBytes.qualified.value, 7_000)
        XCTAssertEqual(sample.residentBytes.confirmed.value, 100)
        XCTAssertEqual(sample.residentBytes.qualified.value, 700)
        XCTAssertEqual(sample.threads.confirmed.value, 10)
        XCTAssertEqual(sample.threads.qualified.value, 70)
    }

    func testAPossibleProcessIsNeverPromotedByBeingCountedWithConfirmedOnes() {
        let sample = snapshot([process(1, strength: .decisive), process(2, strength: .moderate)])
        XCTAssertEqual(sample.processes.map(\.ownership.confidence), [.confirmed, .possible])
        // Reading the aggregate cannot change what the evidence said.
        _ = sample.footprintBytes
        _ = sample.processCount
        XCTAssertEqual(sample.processes.map(\.ownership.confidence), [.confirmed, .possible])
    }

    func testAnApplicationWhoseProcessesAreAllEstablishedHasNothingExtraToSay() {
        let sample = snapshot([process(1, strength: .decisive), process(2, strength: .decisive)])
        XCTAssertNil(sample.qualifiedSummary)
        XCTAssertFalse(sample.footprintBytes.hasQualified)
        let stated = sample.footprintBytes.stated(qualifiedAs: nil) { "\($0)" }
        XCTAssertEqual(stated.value, "200")
        XCTAssertNil(stated.qualification,
                     "The ordinary application's numbers stay bare numbers.")
    }

    func testTheWeakerProcessesAreNamedByGradeOnlyWhenTheyShareOne() {
        XCTAssertEqual(snapshot([process(1, strength: .decisive),
                                 process(2, strength: .moderate),
                                 process(3, strength: .moderate)]).qualifiedSummary,
                       "2 possible")
        XCTAssertEqual(snapshot([process(1, strength: .strong)]).qualifiedSummary, "1 likely")
        // Two grades have no average, so neither is spoken for the other.
        let mixed = snapshot([process(1, strength: .strong), process(2, strength: .moderate)])
        XCTAssertEqual(mixed.qualifiedSummary, "2 on weaker evidence")
    }

    func testNoAggregateReportsAConfidenceOfItsOwn() {
        let sample = snapshot([process(1, strength: .decisive), process(2, strength: .moderate)])
        let stated = sample.footprintBytes.stated(qualifiedAs: sample.qualifiedSummary) { "\($0)" }
        let spoken = [stated.value, stated.qualification].compactMap { $0 }.joined(separator: " ")
        for invented in ["%", "80", "average", "score", "confidence"] {
            XCTAssertFalse(spoken.lowercased().contains(invented),
                           "An aggregate may not invent arithmetic on confidence: \(spoken)")
        }
    }

    // MARK: Weaker processes stay inspectable

    func testAWeakerProcessIsSeparatedFromTheTotalAndNotDroppedFromTheSnapshot() {
        let sample = snapshot([process(1, strength: .decisive), process(2, strength: .moderate)])
        XCTAssertEqual(sample.processes.count, 2,
                       "Qualifying a contribution must not delete the observation.")
        XCTAssertEqual(sample.process(ProcessIdentity(pid: 2, startedAt: base))?.pid, 2)
        XCTAssertEqual(sample.treeRows().count, 2, "It is still listed with its evidence.")
        XCTAssertEqual(sample.breakdown(since: .empty).first?.count, 2)
    }

    func testTheReasonForConsideringAWeakerProcessTravelsWithIt() {
        let sample = snapshot([process(2, strength: .moderate)])
        let considered = sample.qualifiedProcesses.first
        XCTAssertFalse(considered?.ownership.evidence.isEmpty ?? true,
                       "A process shown at all must be able to say why it was.")
        XCTAssertEqual(considered?.ownership.confidence, .possible)
    }

    // MARK: Runtime evidence and ownership do not contaminate each other

    func testWeakerOwnershipDoesNotWeakenWhatWasObservedOfThatProcess() {
        let sample = snapshot([process(2, strength: .moderate, footprint: 4_096)])
        let possible = sample.qualifiedProcesses[0]
        XCTAssertEqual(possible.ownership.confidence, .possible)
        XCTAssertEqual(possible.metrics.physicalFootprintBytes, 4_096,
                       "Whether the process belongs to this application is a separate question from what macOS charged it.")
        XCTAssertEqual(sample.footprintBytes.qualified.measured, 1,
                       "The reading is a reading. It is filed under the weaker population, not doubted.")
    }

    func testAConfirmedObservationDoesNotStrengthenTheOwnershipItWasObservedUnder() {
        let sample = snapshot([process(2, strength: .moderate, footprint: 1_000_000,
                                       threads: 40, cpu: .seconds(9))])
        XCTAssertEqual(sample.qualifiedProcesses[0].ownership.confidence, .possible,
                       "A process being busy and readable is not evidence that it belongs here.")
        XCTAssertEqual(sample.confirmedProcesses.count, 0)
    }

    // MARK: Absence is never zero

    func testAProcessThatReportedNothingAddsNothingAndIsCountedAsUnread() {
        let sample = snapshot([
            process(1, strength: .decisive, footprint: 1_000),
            process(2, strength: .decisive, footprint: nil)
        ])
        let footprint = sample.footprintBytes.confirmed
        XCTAssertEqual(footprint.value, 1_000)
        XCTAssertEqual(footprint.measured, 1)
        XCTAssertEqual(footprint.unmeasured, 1)
        XCTAssertFalse(footprint.isComplete,
                       "A sum missing a contributor is a subtotal, whatever it is called.")
    }

    func testARealZeroIsAMeasurementAndStaysOne() {
        let sample = snapshot([process(1, strength: .decisive, footprint: 0)])
        let footprint = sample.footprintBytes.confirmed
        XCTAssertEqual(footprint.value, 0)
        XCTAssertEqual(footprint.measured, 1)
        XCTAssertTrue(footprint.isComplete)
        XCTAssertEqual(footprint.reading, 0, "Measured zero is an answer and reads as one.")
    }

    func testAMeasurementNothingReportedHasNoReadingRatherThanAZeroOne() {
        let sample = snapshot([
            process(1, strength: .decisive, footprint: nil),
            process(2, strength: .decisive, footprint: nil)
        ])
        let footprint = sample.footprintBytes.confirmed
        XCTAssertTrue(footprint.isUnmeasured)
        XCTAssertNil(footprint.reading,
                     "Nothing was added, so the zero inside is an absence and must not escape as a value.")
        let stated = sample.footprintBytes.stated(qualifiedAs: nil) { "\($0)" }
        XCTAssertNil(stated.value, "A surface is handed no number to draw.")
        XCTAssertEqual(stated.qualification, "no process reported this")
    }

    func testAMixedKnownAndUnknownTotalIsNeverPresentedAsComplete() {
        let sample = snapshot([
            process(1, strength: .decisive, footprint: 1_000),
            process(2, strength: .decisive, footprint: nil),
            process(3, strength: .decisive, footprint: nil)
        ])
        let stated = sample.footprintBytes.stated(qualifiedAs: nil) { "\($0)" }
        XCTAssertEqual(stated.value, "1000")
        XCTAssertEqual(stated.qualification, "measured across 1 of 3 processes",
                       "The figure is true and is not everything, and the sentence says both.")
    }

    func testTheTwoQualificationsAppearTogetherWhenBothApply() {
        let sample = snapshot([
            process(1, strength: .decisive, footprint: 1_000),
            process(2, strength: .decisive, footprint: nil),
            process(3, strength: .moderate, footprint: 500)
        ])
        let stated = sample.footprintBytes.stated(qualifiedAs: sample.qualifiedSummary) { "\($0)" }
        XCTAssertEqual(stated.value, "1000")
        XCTAssertEqual(stated.qualification,
                       "+500 from 1 possible · measured across 2 of 3 processes")
    }

    func testAnUnreadableWeakerProcessIsNotCreditedWithAContribution() {
        let sample = snapshot([
            process(1, strength: .decisive, footprint: 1_000),
            process(2, strength: .moderate, footprint: nil)
        ])
        let stated = sample.footprintBytes.stated(qualifiedAs: sample.qualifiedSummary) { "\($0)" }
        XCTAssertEqual(stated.qualification, "measured across 1 of 2 processes",
                       "Nothing was read from it, so there is no contribution to name.")
    }

    // MARK: CPU

    func testAProcessWithNoRateYetCountsAsUnmeasuredRatherThanIdle() {
        let sample = snapshot([process(1, strength: .decisive, cpu: .seconds(1))])
        // Against an empty predecessor no rate can be derived for anything.
        let cpu = sample.cpuPercentage(since: .empty)
        XCTAssertTrue(cpu.confirmed.isUnmeasured)
        XCTAssertNil(cpu.confirmed.reading,
                     "The first sample of a session must not report a busy application at 0%.")
    }

    func testARateIsDerivedOnlyBetweenTwoSamplesAndIsSplitByPopulation() {
        let first = snapshot([process(1, strength: .decisive, cpu: .seconds(1)),
                              process(2, strength: .moderate, cpu: .seconds(1))], at: 0)
        let second = snapshot([process(1, strength: .decisive, cpu: .seconds(2)),
                               process(2, strength: .moderate, cpu: .seconds(4))], at: 1)
        let cpu = second.cpuPercentage(since: first)
        XCTAssertEqual(cpu.confirmed.value, 100, accuracy: 0.001)
        XCTAssertEqual(cpu.qualified.value, 300, accuracy: 0.001)
    }

    // MARK: The breakdown

    func testAClassificationRowSplitsByOwnershipBecauseAClassificationIsNotOne() {
        // Two updaters: one shipped inside the bundle, one found elsewhere and only resembling
        // this application. They share a row and do not share a grade.
        let sample = snapshot([
            process(1, strength: .decisive, classification: .updater, footprint: 10),
            process(2, strength: .moderate, classification: .updater, footprint: 90)
        ])
        let row = sample.breakdown(since: .empty).first
        XCTAssertEqual(row?.count, 2)
        XCTAssertEqual(row?.processCount.confirmed.value, 1)
        XCTAssertEqual(row?.processCount.qualified.value, 1)
        XCTAssertEqual(row?.footprintBytes.confirmed.value, 10)
        XCTAssertEqual(row?.footprintBytes.qualified.value, 90)
    }

    func testARowNothingCouldBeMeasuredInOffersNoFigureToDraw() {
        let sample = snapshot([
            process(1, strength: .decisive, classification: .privilegedHelper, footprint: nil,
                    resident: nil, threads: nil, cpu: nil)
        ])
        let row = sample.breakdown(since: .empty).first
        XCTAssertNil(row?.footprintBytes.everything.stated { "\($0)" }.value,
                     "This row showed 0 bytes for a process macOS refused to measure.")
        XCTAssertNil(row?.cpuPercentage.everything.stated { "\($0)" }.value)
    }

    func testARowOfOnlyWeakerProcessesStillReportsWhatThoseProcessesReported() {
        // The first attempt at this fix took the established half of every figure, which said
        // "not read" of a row whose every process had answered. Qualifying a contribution may
        // not turn an observation into an absence.
        let sample = snapshot([
            process(1, strength: .decisive, classification: .main, footprint: 10),
            process(2, strength: .moderate, classification: .backgroundService, footprint: 900)
        ])
        let rows = sample.breakdown(since: .empty)
        let service = rows.first { $0.classification == .backgroundService }
        XCTAssertEqual(service?.footprintBytes.confirmed.measured, 0)
        XCTAssertEqual(service?.footprintBytes.everything.stated { "\($0)" }.value, "900",
                       "Every process in this row reported, so the row has a figure.")
        XCTAssertEqual(service?.processCount.qualified.value, 1,
                       "And the row says the membership is the part that is not established.")
    }

    // MARK: Population arithmetic

    func testAskingForEverythingIsADecisionAndStillCarriesItsPopulation() {
        let sample = snapshot([
            process(1, strength: .decisive, footprint: 3),
            process(2, strength: .moderate, footprint: 4),
            process(3, strength: .moderate, footprint: nil)
        ])
        let whole = sample.footprintBytes.everything
        XCTAssertEqual(whole.value, 7)
        XCTAssertEqual(whole.measured, 2)
        XCTAssertEqual(whole.unmeasured, 1)
        XCTAssertEqual(whole.contributors, 3)
        XCTAssertFalse(whole.isComplete)
    }

    func testAnEmptySnapshotMeasuresNothingRatherThanMeasuringZero() {
        let sample = snapshot([])
        XCTAssertTrue(sample.footprintBytes.everything.isUnmeasured)
        XCTAssertNil(sample.footprintBytes.everything.reading)
        XCTAssertNil(sample.qualifiedSummary)
        XCTAssertEqual(sample.processCount.everything.value, 0)
    }

    // MARK: No vendor knows anything here

    func testAggregationNamesNoApplicationVendorOrPath() {
        let source = try? String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AppAnatomy/Engine/RunningProcess.swift"), encoding: .utf8)
        let text = (source ?? "").lowercased()
        for vendor in ["chatgpt", "openai", "1password", "agilebits", "electron", "microsoft",
                       "vscode", "nordvpn", "sparkle", "google", "chrome"] {
            XCTAssertFalse(text.contains(vendor),
                           "Aggregation is decided by evidence grades, never by who made the code: \(vendor)")
        }
    }
}
